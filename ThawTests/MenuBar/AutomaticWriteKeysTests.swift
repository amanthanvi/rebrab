//
//  AutomaticWriteKeysTests.swift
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

/// MB-SEC-037: automatic passes write only Rebrab's keys, except drift correction, which restores the drifted Visible
/// items' recorded order. Each repair-lane work, holding the permit the lane gives it, runs through the real store
/// against a fake order table, and tries every write a pass can make: reorder every item, patch every key, remove
/// every key. Only Rebrab's own keys change, or under drift correction exactly the drifted key; the rest of the
/// table is left as it was.
@MainActor
@Suite("Automatic passes write only Rebrab's keys (MB-SEC-037)", .serialized)
struct AutomaticWriteKeysTests {
    /// Which works an explicit edit can run as. Exhaustive, so a new work has to be placed here.
    nonisolated enum Kind { case automatic, driftCorrection, explicitWhenAsked }

    nonisolated static func kind(_ work: RepairOrchestrator.Work) -> Kind {
        switch work {
        case .structuralNormalization, .postRestrictionRepair, .overflowRebalance, .deferredLayoutReconcile,
             .arrivalOrderRestore, .storeHygiene, .revealReconcile, .preRevealOrder, .standInMerge:
            .automatic
        case .driftCorrection:
            .driftCorrection
        // Run inside an explicit edit when the user asks (a Layout edit, a profile, a move from a menu); outside one,
        // the same rule holds as for an automatic pass, which the test below checks for them too.
        case .authoredOrderApply, .profileLayoutApply, .manualLayoutEdit, .itemMove, .permissionReset:
            .explicitWhenAsked
        }
    }

    @Test("The automatic works are the ones the boundary names")
    func automaticWorks() {
        let automatic = RepairOrchestrator.Work.allCases.filter { Self.kind($0) == .automatic }
        #expect(Set(automatic) == [
            .structuralNormalization, .postRestrictionRepair, .overflowRebalance, .deferredLayoutReconcile,
            .arrivalOrderRestore, .storeHygiene, .revealReconcile, .preRevealOrder, .standInMerge,
        ])
    }

    @Test(
        "Outside an explicit edit, a pass holding the work's permit changes only Rebrab's own keys",
        arguments: RepairOrchestrator.Work.allCases.filter { AutomaticWriteKeysTests.kind($0) != .driftCorrection }
    )
    func onlyOwnKeys(_ work: RepairOrchestrator.Work) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = fixture.table()
        // Scheduled from inside an edit's task, as a pass can be: the automatic task drops the edit's mark.
        let task = ExplicitLayoutEdit.perform {
            ExplicitLayoutEdit.automaticTask { await fixture.tryEveryWrite(as: work) }
        }
        await task.value
        let after = fixture.table()
        let changed = Fixture.changedKeys(before, after)
        #expect(changed == fixture.ownKeys, "\(work) changed \(changed.sorted())")
        #expect(after.filter { !fixture.ownKeys.contains($0.key) } == before.filter { !fixture.ownKeys.contains($0.key) })
    }

    @Test("Drift correction changes exactly the drifted Visible item's key: no other user key, no Apple key, not Rebrab's own")
    func driftCorrectionOnlyTheDriftedKey() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = fixture.table()
        let drifted = Fixture.userB
        let scope = DriftCorrectionScope.Scope(identifiers: [fixture.b.canonicalIdentifier], keys: [drifted])
        let task = ExplicitLayoutEdit.automaticTask {
            await DriftCorrectionScope.$current.withValue(scope) { await fixture.tryEveryWrite(as: .driftCorrection) }
        }
        await task.value
        let after = fixture.table()
        #expect(Fixture.changedKeys(before, after) == [drifted])
        #expect(after.filter { $0.key != drifted } == before.filter { $0.key != drifted })
    }

    // MARK: Fixture

    /// A bar of two user apps, Rebrab's divider and icon, Wi-Fi and the Clock, with one user key the bar doesn't draw.
    /// Higher values sit further left.
    @MainActor
    final class Fixture {
        static let userA = "status:com.example.a::A"
        static let userB = "status:com.example.b::B"
        static let undrawn = "status:com.example.gone::G"
        let ownKeys: Set<String>
        let a: MenuBarItem
        let b: MenuBarItem
        private let items: [MenuBarItem]
        private let store: PermittedPositionStore
        private let preferences: InMemoryPreferences
        private let directory: URL

        init() throws {
            let own = try #require(OrderWriteOrigin.ownLocation)
            let divider = "status:\(own)::Thaw.ControlItem.Hidden", icon = "status:\(own)::Thaw.ControlItem.Visible"
            ownKeys = [divider, icon]
            let table: [String: Double] = [
                Self.userA: 600, divider: 550, icon: 500, Self.userB: 450, Self.undrawn: 400, "module:WiFi": 220.5, "module:Clock": 0,
            ]
            directory = FileManager.default.temporaryDirectory.appending(path: "AutomaticWriteKeysTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            preferences = InMemoryPreferences([
                .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
            ])
            let control = MenuBarController(
                stateDirectory: directory, preferences: preferences, home: "/nonexistent",
                lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: Bar(), requiresGrants: false
            )
            store = PermittedPositionStore(wrapping: MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)))
            a = Self.app("a", "A", x: 1000)
            b = Self.app("b", "B", x: 1090)
            items = [a, Self.own("Thaw.ControlItem.Hidden", x: 1030), Self.own("Thaw.ControlItem.Visible", x: 1060), b]
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }

        func table() -> [String: Double] {
            guard let table = try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent")))
            else { return [:] }
            return Dictionary(uniqueKeysWithValues: table.keys.compactMap { key in table[key].map { (key.rawValue, $0) } })
        }

        static func changedKeys(_ before: [String: Double], _ after: [String: Double]) -> Set<String> {
            Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        }

        /// Every write a pass can make, under the permit the lane gives work: reverse the whole bar, move every key
        /// three points left (which keeps their order), then remove every key.
        func tryEveryWrite(as work: RepairOrchestrator.Work) async {
            let lane = RepairLane()
            guard let hold = await lane.enter(work) else {
                Issue.record("the lane didn't admit \(work)")
                return
            }
            defer { lane.leave(hold) }
            let permit = StoreWritePermit(hold)
            _ = store.applyOrder(
                desiredOrder: items.reversed().map(\.uniqueIdentifier), liveItems: items, experimentalSystemItemHiding: false, permit: permit
            )
            let current = table()
            _ = store.patchPositions(current.filter { $0.value > 0 }.mapValues { $0 + 3 }, permit: permit)
            _ = store.removePositions(Set(current.keys), permit: permit)
        }

        private static func app(_ name: String, _ title: String, x: Double) -> MenuBarItem {
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: title, instanceIndex: 0),
                windowID: CGWindowID(x * 10) + 1, ownerPID: 100, sourcePID: Bar.pid(name),
                bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
            )
        }

        private static func own(_ title: String, x: Double) -> MenuBarItem {
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .string(Bundle.main.bundleIdentifier ?? "rebrab"), title: title, instanceIndex: 0),
                windowID: CGWindowID(x * 10) + 1, ownerPID: ProcessInfo.processInfo.processIdentifier,
                sourcePID: ProcessInfo.processInfo.processIdentifier,
                bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
            )
        }
    }

    /// The bar the fixture's table describes: A, Rebrab's divider and icon, B, Wi-Fi and the Clock, drawn left to
    /// right; G isn't drawn.
    struct Bar: BarReading {
        nonisolated static func pid(_ name: String) -> Int32 {
            ["a": 999_231, "b": 999_232][name] ?? 999_230
        }

        func snapshot() throws -> MenuBarSnapshot {
            let own = ProcessInfo.processInfo.processIdentifier
            let items = [
                DrawnItem(kind: .statusItem, frame: CGRect(x: 1000, y: 0, width: 24, height: 24), ownerPID: Self.pid("a"),
                          bundleID: "com.example.a", bundlePath: "/Applications/a.app", executableName: "a"),
                DrawnItem(kind: .statusItem, frame: CGRect(x: 1030, y: 0, width: 24, height: 24), ownerPID: own, bundleID: Bundle.main.bundleIdentifier,
                          bundlePath: Bundle.main.bundlePath, executableName: Bundle.main.executableURL?.lastPathComponent),
                DrawnItem(kind: .statusItem, frame: CGRect(x: 1060, y: 0, width: 24, height: 24), ownerPID: own, bundleID: Bundle.main.bundleIdentifier,
                          bundlePath: Bundle.main.bundlePath, executableName: Bundle.main.executableURL?.lastPathComponent),
                DrawnItem(kind: .statusItem, frame: CGRect(x: 1090, y: 0, width: 24, height: 24), ownerPID: Self.pid("b"),
                          bundleID: "com.example.b", bundlePath: "/Applications/b.app", executableName: "b"),
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1310, y: 0, width: 24, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.wifi"),
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"),
            ]
            return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: items.enumerated().map { index, item in
                var item = item
                item.childIndex = index
                return item
            })
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }
}
