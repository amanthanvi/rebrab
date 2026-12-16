//
//  HiddenBarGateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// No order write while macOS auto-hides the system menu bar (HiddenBarGate): MenuBarAgent's bar read is empty then,
/// so nothing on the bar can be placed for certain. An explicit edit is refused with a reason; an automatic pass skips.
@MainActor
@Suite(.serialized)
struct HiddenBarGateTests {
    @Test("A hidden bar writes nothing: an explicit edit is refused, an automatic pass skips; a drawn or unknown bar writes")
    func theDecision() {
        #expect(HiddenBarGate.decision(barDrawn: false, isExplicit: true) == .refuse)
        #expect(HiddenBarGate.decision(barDrawn: false, isExplicit: false) == .skip)
        for explicit in [true, false] {
            #expect(HiddenBarGate.decision(barDrawn: true, isExplicit: explicit) == .write)
            // Unknown (no bar window, or the window list couldn't be read) is never taken as hidden.
            #expect(HiddenBarGate.decision(barDrawn: nil, isExplicit: explicit) == .write)
        }
    }

    /// Why the gate exists: seen live, the bar read of an auto-hidden bar lists nothing, and on an empty read an
    /// overflowed item places as hidden (not drawn), which a plan would treat as free to move past.
    @Test("On the empty bar read of a hidden bar, an overflowed item places as hidden")
    func anEmptyReadLosesTheOverflow() throws {
        let o = app("u1", "U1", x: 900)
        let chevron = DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 1000, y: 0, width: 18, height: 24), ownerPID: 1, childIndex: 1)
        let drawn = DrawnItem(
            kind: .statusItem, frame: CGRect(x: 900, y: 0, width: 24, height: 24), ownerPID: Self.pid("u1"),
            bundleID: "com.example.u1", bundlePath: "/Applications/u1.app", executableName: "u1", childIndex: 0
        )
        let shown = MechanismPositionStore.BarOverflow(edge: chevron.frame.maxX, drawn: [drawn, chevron])
        #expect(MechanismPositionStore.place(of: o, key: nil, on: shown) == .overflow)
        #expect(MechanismPositionStore.place(of: o, key: nil, on: MechanismPositionStore.BarOverflow()) == .hidden)
    }

    @Test("With the bar hidden the writer doesn't plan or write, and tells Layout only for an explicit edit")
    func theWriterHoldsBack() throws {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let refusals = Refusals()
        let observer = refusals.observe()
        defer { refusals.center.removeObserver(observer) }
        let before = table(in: preferences)
        for explicit in [true, false] {
            var planned = 0
            let written = refusals.during {
                HiddenBarGate.$barDrawn.withValue({ false }) {
                    ExplicitLayoutEdit.$isActive.withValue(explicit) {
                        holding {
                            store.write(.orderItems(count: 1)) { _ in
                                planned += 1
                                return [PositionChange(key: ItemKey("status:com.example.u1::U1"), from: 300, to: 250)]
                            }
                        }
                    }
                }
            }
            #expect(written.isEmpty && planned == 0, "explicit \(explicit): nothing planned or written")
        }
        #expect(table(in: preferences) == before)
        #expect(refusals.messages == [HiddenBarGate.refusal.message], "only the explicit edit is told why")
    }

    @Test("An explicit Layout move writes nothing while the bar is hidden, is told why once, and lands once it's drawn")
    func aLayoutMoveWaitsForTheBar() throws {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let refusals = Refusals()
        let observer = refusals.observe()
        defer { refusals.center.removeObserver(observer) }
        let u1 = app("u1", "U1", x: 1000), u2 = app("u2", "U2", x: 1030)
        let move = { (drawn: Bool?) in
            HiddenBarGate.$barDrawn.withValue({ drawn }) {
                ExplicitLayoutEdit.perform {
                    EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(u2.uniqueIdentifier)]) {
                        holding { store.applyOrder(desiredOrder: [u2, u1].map(\.uniqueIdentifier), liveItems: [u1, u2], experimentalSystemItemHiding: false) }
                    }
                }
            }
        }
        let before = table(in: preferences)
        #expect(refusals.during { move(false) }.isEmpty)
        #expect(table(in: preferences) == before)
        // Refused at the edit's start (editing), once, with the reason and its remedy.
        #expect(refusals.messages == [HiddenBarGate.refusal.message])
        #expect(HiddenBarGate.refusal.message.contains("main display") && HiddenBarGate.refusal.message.contains("System Settings › Menu Bar"))
        #expect(refusals.during { move(true) } == ["status:com.example.u2::U2"], "the same move writes once the bar is drawn")
        let after = table(in: preferences)
        #expect((after["status:com.example.u2::U2"] ?? 0) > (after["status:com.example.u1::U1"] ?? 0), "U2 is left of U1 now")
    }

    /// An auto-hidden bar's empty read shows no item drawn, so every live key would look stale to the table's hygiene.
    @Test("With the bar hidden no key is removed from the table; once it's drawn a stale one is")
    func noKeyIsRemovedWhileTheBarIsHidden() throws {
        let (store, preferences, directory) = make(extra: ["status:com.example.gone::G": 500])
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys: Set = ["status:com.example.gone::G", "status:com.example.u1::U1"]
        let hold = PositionWriteHold(label: "test") { true }
        // As the user's edit, so another app's keys may go (an automatic removal takes only Rebrab's own).
        let remove = { (drawn: Bool?) in
            try HiddenBarGate.$barDrawn.withValue({ drawn }) {
                try ExplicitLayoutEdit.$isActive.withValue(true) { try store.removePositions(keys, hold: hold) }
            }
        }
        let hidden = try remove(false)
        #expect(hidden.isEmpty)
        #expect(table(in: preferences)["status:com.example.gone::G"] == 500)
        // The hidden bar's own read, empty, with the window server unsure: still nothing removed.
        let (emptyStore, emptyPreferences, emptyDirectory) = make(extra: ["status:com.example.gone::G": 500], reader: EmptyBar())
        defer { try? FileManager.default.removeItem(at: emptyDirectory) }
        let fromEmpty = try ExplicitLayoutEdit.$isActive.withValue(true) { try emptyStore.removePositions(keys, hold: hold) }
        #expect(fromEmpty.isEmpty && table(in: emptyPreferences)["status:com.example.gone::G"] == 500)
        let drawn = try remove(true)
        #expect(drawn == ["status:com.example.gone::G"], "U1 is drawn, so only the stale key goes")
        #expect(table(in: preferences)["status:com.example.u1::U1"] == 300)
    }

    /// #53 round 1, 1: the window server's answer can be unknown (mid-slide, a pinned or cached read, MenuBarAgent
    /// restarting) while the read lists nothing; the read alone holds the writer back.
    @Test("An empty bar read writes nothing and removes nothing, whatever the window server says")
    func anEmptyReadIsNoRead() throws {
        let u1 = app("u1", "U1", x: 1000), u2 = app("u2", "U2", x: 1030)
        for drawn in [nil, true] as [Bool?] {
            let (store, preferences, directory) = make(extra: ["status:com.example.gone::G": 500], reader: EmptyBar())
            defer { try? FileManager.default.removeItem(at: directory) }
            let refusals = Refusals()
            let observer = refusals.observe()
            defer { refusals.center.removeObserver(observer) }
            let before = table(in: preferences)
            let written = refusals.during {
                HiddenBarGate.$barDrawn.withValue({ drawn }) {
                    ExplicitLayoutEdit.perform {
                        EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(u2.uniqueIdentifier)]) {
                            holding { store.applyOrder(desiredOrder: [u2, u1].map(\.uniqueIdentifier), liveItems: [u1, u2], experimentalSystemItemHiding: false) }
                        }
                    }
                }
            }
            let removed = try HiddenBarGate.$barDrawn.withValue({ drawn }) {
                try ExplicitLayoutEdit.$isActive.withValue(true) {
                    try store.removePositions(["status:com.example.gone::G"], hold: PositionWriteHold(label: "test") { true })
                }
            }
            #expect(written.isEmpty && removed.isEmpty, "drawn \(String(describing: drawn))")
            #expect(table(in: preferences) == before)
            #expect(refusals.messages == [HiddenBarGate.refusal.message], "the edit is told why, once")
        }
    }

    /// #53 round 1, 6 and 10: a patch is an order write and waits for the bar; a rollback puts recorded values back
    /// with no bar read, so it isn't held back.
    @Test("While the bar is hidden a patch writes nothing, and a rollback still puts values back")
    func thePatchWaitsAndTheRollbackDoesnt() throws {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = "status:com.example.u1::U1"
        let quiet = Refusals()
        let patched = try quiet.during {
            try HiddenBarGate.$barDrawn.withValue({ false }) {
                try ExplicitLayoutEdit.$isActive.withValue(true) {
                    try store.patchPositions([key: 250], hold: PositionWriteHold(label: "test") { true })
                }
            }
        }
        #expect(patched.isEmpty && table(in: preferences)[key] == 300, "the patch waits for the bar")
        HiddenBarGate.$barDrawn.withValue({ false }) {
            ExplicitLayoutEdit.$isActive.withValue(true) {
                PermittedPositionStore(wrapping: store).rollBack([key], to: [key: 290], permit: TestWritePermit.make())
            }
        }
        #expect(table(in: preferences)[key] == 290, "the rollback wrote")
    }

    // MARK: Helpers

    /// The refusals posted while a test runs, on a center of its own (MechanismPositionStore.refusalCenter), so other
    /// suites running at the same time neither see them nor add to them.
    @MainActor
    private final class Refusals {
        var messages: [String] = []
        let center = NotificationCenter()

        func observe() -> any NSObjectProtocol {
            center.addObserver(forName: MechanismPositionStore.unnamedItemRefused, object: nil, queue: nil) { note in
                let message = (note.object as? LayoutBarFeedbackCenter.Refusal)?.message ?? ""
                MainActor.assumeIsolated { self.messages.append(message) }
            }
        }

        func during<T>(_ body: () throws -> T) rethrows -> T {
            try MechanismPositionStore.$refusalCenter.withValue(center, operation: body)
        }
    }

    /// A bar read that succeeds and lists nothing, as an auto-hidden bar's does.
    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot { MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) }
        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    /// Two apps' items, U1 drawn left of U2, as their keys order them.
    private struct Bar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [("u1", 1000.0), ("u2", 1030.0)].enumerated().map { index, entry in
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: entry.1, y: 0, width: 24, height: 24), ownerPID: HiddenBarGateTests.pid(entry.0),
                    bundleID: "com.example.\(entry.0)", bundlePath: "/Applications/\(entry.0).app", executableName: entry.0, childIndex: index
                )
            })
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    /// A real PID would let the position store substitute a running app for the fixture.
    nonisolated static func pid(_ name: String) -> Int32 {
        name == "u1" ? 999_311 : 999_312
    }

    private func app(_ name: String, _ title: String, x: Double) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 1, ownerPID: 100, sourcePID: Self.pid(name),
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    private func make(extra: [String: Double] = [:], reader: any BarReading = Bar()) -> (MechanismPositionStore, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HiddenBarGateTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let table = ["module:Clock": 0, "status:com.example.u1::U1": 300, "status:com.example.u2::U2": 280].merging(extra) { $1 }
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: reader, requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), preferences, directory)
    }

    private func table(in preferences: InMemoryPreferences) -> [String: Double] {
        let read = try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent")))
        return Dictionary(uniqueKeysWithValues: (read?.keys ?? []).compactMap { key in read?[key].map { (key.rawValue, $0) } })
    }

    private func holding<T>(_ body: () throws -> T) rethrows -> T {
        try PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }, operation: body)
    }
}
