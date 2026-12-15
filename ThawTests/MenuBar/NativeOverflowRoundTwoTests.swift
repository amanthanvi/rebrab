//
//  NativeOverflowRoundTwoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import os
import Testing
@testable import Thaw

/// #76 councils 1 and 2: the overflow answer read only from caches and warmed off the main actor at a bounded rate, its
/// hold landing on its own without spinning, the listing of macOS's folded set item by item and per display from reads
/// made off the main actor, and presses that need positive identity.
/// The six tests that build an AppState or a MenuBarItemManager run on a scratch store, since those write Defaults
/// (the hidden sidebar panes, the failure ledger), with the suite's ten minutes: a shorter limit would count their wait
/// at the store's gate. Each other test keeps two minutes and doesn't wait there, so the timing tests run as they did.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(10)))
struct NativeOverflowRoundTwoTests {
    @MainActor
    final class Hider: SectionHiding {
        var unavailableReason: String?
        var isPerApp = false
        var perAppHidden: Set<String> = []
        var perAppUntracked: Set<String> = []
        var perAppChangedExternally: Set<String> = []
        func userWantsHidden(_: Set<String>) { /* Not asked here. */ }
        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
            .applied(plan)
        }
    }

    @MainActor
    final class Context: SectionControlContext {
        var liveItems: [MenuBarItem] = []
        var savedSectionOrder: [String: [String]] = [:]
        var tempShowInterval: TimeInterval = 1
        var overflowChanges = 0
        var resets = 0
        func isMenuOpen(forItem _: String) async -> Bool {
            false
        }

        func hidingDidChange() { /* Nothing follows. */ }
        func revealWillStart(alreadyRevealed _: Bool) { /* Nothing follows. */ }
        func restoreOrder(revealing _: MenuBarSectionName) async { /* Nothing follows. */ }
        func orderDidCommit() { /* Nothing follows. */ }
        func nativeOverflowDidChange() {
            overflowChanges += 1
        }

        func nativeOverflowWasReset() {
            resets += 1
            presence?.invalidate()
        }

        /// As the app's context does, a reset drops the presence's folded sets.
        var presence: NativeOverflowPresence?
    }

    /// A bar read the test changes between looks.
    @MainActor
    private final class ReadBox {
        var read: MenuBarSnapshot?
    }

    @MainActor
    private final class Counter {
        var value = 0
    }

    let chevron = CGRect(x: 995, y: 1, width: 18, height: 30)

    func fullBar() -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
    }

    func roomyBar() -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 1),
        ])
    }

    func controller(context: Context? = nil, hider: Hider = Hider()) throws -> RebrabSectionController {
        let defaults = try #require(UserDefaults(suiteName: "NativeOverflowRoundTwoTests-\(UUID())"))
        return RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: ["com.rebrab"])
    }

    private func item(_ name: String, x: CGFloat, pid: pid_t = 200, title: String? = nil) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: title ?? name.uppercased(), instanceIndex: 0),
            windowID: CGWindowID(x), ownerPID: 100, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 32, height: 24), title: title ?? name.uppercased(), isOnScreen: true
        )
    }

    func mainDisplay() throws -> CGDirectDisplayID {
        let main = CGMainDisplayID()
        try #require(CGDisplayBounds(main).contains(CGPoint(x: 864, y: 1)), "the main display holds the bar's middle")
        return main
    }

    // MARK: The answer (round 1, items 1 and 2; round 2, items 1 and 2)

    @Test("The live store is found in either arrangement: Manual wraps it in a read-only store", .timeLimit(.minutes(2)))
    func theLiveStoreInBothModes() {
        let directory = FileManager.default.temporaryDirectory.appending(path: "NativeOverflowRoundTwoTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        #expect(NativeOverflowSignals.liveStore(store) === store, "Automatic")
        #expect(NativeOverflowSignals.liveStore(ReadOnlyPositionStore(wrapping: store)) === store, "Manual")
    }

    @Test("A cold or stale probe memo is no answer: nothing known, and one warm is started off the main actor, not a chain", .timeLimit(.minutes(2)))
    func aColdMemoIsUnknown() async throws {
        let controller = try controller()
        let main = try mainDisplay()
        let warmed = Counter()
        // The rate limit out of the way, so only the rule that a warm's own look never warms can stop a chain.
        RebrabSectionController.warmInterval = .zero
        defer { RebrabSectionController.warmInterval = .seconds(1) }
        try await NativeOverflowSignals.$barRead.withValue({ nil }) {
            try await NativeOverflowSignals.withProbe({ _ in nil }) {
                try await NativeOverflowSignals.$warm.withValue({ _ in warmed.value += 1 }) {
                    #expect(controller.filteredOverflowState(on: main) == .unknown)
                    let didWarm = try await eventually { warmed.value >= 1 }
                    #expect(didWarm, "one warm")
                    // Fixed: that no more warms follow.
                    try await Task.sleep(for: .milliseconds(300))
                    #expect(warmed.value == 1, "one warm; its own look warms no more")
                }
            }
        }
        #expect(NativeOverflowSignals.sweep(nil) == .unfinished)
    }

    /// Round 2's council: a cached failure read as nothing known, so every look started a warm, and each warm's look
    /// started another.
    @Test("A bar that never reads is known (no read), so looks in a loop warm at most about once a second", .timeLimit(.minutes(2)))
    func theWarmLoopStops() async throws {
        let controller = try controller()
        let main = try mainDisplay()
        let warmed = Counter()
        try await NativeOverflowSignals.$barRead.withValue({ .noRead }) {
            try await NativeOverflowSignals.withProbe({ _ in nil }) {
                try await NativeOverflowSignals.$warm.withValue({ _ in warmed.value += 1 }) {
                    let start = ContinuousClock.now
                    while start.duration(to: .now) < .seconds(1) {
                        _ = controller.filteredOverflowState(on: main)
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    #expect(warmed.value <= 2, "warmed \(warmed.value) times in a second")
                }
            }
        }
        warmed.value = 0
        controller.overflowObservations = .init()
        // With the probe answering too, a known no-read starts nothing.
        try await NativeOverflowSignals.$barRead.withValue({ .noRead }) {
            try await NativeOverflowSignals.withProbe({ _ in .absent }) {
                try await NativeOverflowSignals.$warm.withValue({ _ in warmed.value += 1 }) {
                    for _ in 0 ..< 20 { _ = controller.filteredOverflowState(on: main) }
                    try await Task.sleep(for: .milliseconds(100))
                    #expect(warmed.value == 0)
                    #expect(controller.filteredOverflowState(on: main) == .inactive, "the probe answers")
                }
            }
        }
    }

    /// #217: the record was a static every controller shared, so one test's controller reset or answered from another's.
    @Test("Each controller keeps its own record of macOS's overflow, and the presence reads only its controller's", .timeLimit(.minutes(2)))
    func eachControllerKeepsItsOwnRecord() throws {
        let looked = try controller()
        let otherHider = Hider()
        let other = try controller(hider: otherHider)
        let main = try mainDisplay()
        let read = roomyBar()
        NativeOverflowSignals.$barRead.withValue({ .read(read) }) {
            NativeOverflowSignals.withProbe({ _ in .absent }) {
                _ = looked.filteredOverflowState(on: main)
            }
        }
        #expect(looked.overflowObservations.filters[main] != nil, "the controller that looked keeps its look")
        #expect(other.overflowObservations.filters.isEmpty, "one that never looked keeps nothing")
        #expect(NativeOverflowPresence.reportedAnswer(of: other, on: main) == .unknown)
        #expect(NativeOverflowPresence.reportedAnswer(of: looked, on: main) == looked.overflowObservations.filters[main]?.reported ?? .unknown)
        // The other controller looks, then stands down, which drops its record and only its record.
        NativeOverflowSignals.$barRead.withValue({ .read(read) }) {
            NativeOverflowSignals.withProbe({ _ in .absent }) {
                _ = other.filteredOverflowState(on: main)
            }
        }
        otherHider.unavailableReason = "standing down"
        other.overflowAvailabilityChanged()
        #expect(other.overflowObservations.filters.isEmpty, "its stand-down dropped its own record")
        #expect(looked.overflowObservations.filters[main] != nil, "and left the other controller's alone")
    }

    @Test("A flip of activity lands once it has held, with no other look, and the context hears of it once", .timeLimit(.minutes(2)))
    func theHoldLandsOnItsOwn() async throws {
        let context = Context()
        let controller = try controller(context: context)
        let main = try mainDisplay()
        let box = ReadBox()
        box.read = roomyBar()
        try await NativeOverflowSignals.$barRead.withValue({ box.read.map { .read($0) } }) {
            try await NativeOverflowSignals.withProbe({ _ in .absent }) {
                #expect(!controller.isNativeOverflowActive(on: main), "roomy")
                let first = context.overflowChanges
                // Onset: one look sees the chevron; nothing else happens.
                box.read = fullBar()
                #expect(!controller.isNativeOverflowActive(on: main), "held back")
                let landed = try await eventually { controller.overflowObservations.filters[main]?.reported?.isActive == true }
                #expect(landed, "landed on its own")
                #expect(context.overflowChanges == first + 1, "told once")
                // Release: the same, back.
                box.read = roomyBar()
                #expect(controller.isNativeOverflowActive(on: main), "held back")
                let released = try await eventually { controller.overflowObservations.filters[main]?.reported?.isActive == false }
                #expect(released, "released on its own")
                #expect(context.overflowChanges == first + 2)
            }
        }
    }

    /// Round 2's council: with the read past 1 s and the memo past 2 s at the deadline, the recheck saw nothing,
    /// scheduled itself at a deadline already past, and spun.
    @Test("A pending flip whose reads have aged is rechecked a bounded number of times, not periodically, and the context hears of it once", .timeLimit(.minutes(2)))
    func theRecheckDoesNotSpin() async throws {
        // Warms allowed often, so a chain that repeated (recheck, warm, recheck) would show in the count.
        RebrabSectionController.warmInterval = .milliseconds(300)
        defer { RebrabSectionController.warmInterval = .seconds(1) }
        let context = Context()
        let controller = try controller(context: context)
        let main = try mainDisplay()
        let box = ReadBox()
        let looks = Counter()
        let warmed = Counter()
        box.read = roomyBar()
        try await NativeOverflowSignals.$barRead.withValue({
            looks.value += 1
            return box.read.map { .read($0) }
        }) {
            try await NativeOverflowSignals.withProbe({ _ in nil }) {
                try await NativeOverflowSignals.$warm.withValue({ _ in warmed.value += 1 }) {
                    #expect(!controller.isNativeOverflowActive(on: main))
                    try await Task.sleep(for: .milliseconds(400))
                    let first = context.overflowChanges
                    box.read = fullBar()
                    #expect(!controller.isNativeOverflowActive(on: main), "pending")
                    // Both age away before the deadline: the recheck can't tell.
                    box.read = nil
                    looks.value = 0
                    try await Task.sleep(for: .seconds(5))
                    #expect(looks.value <= 4, "\(looks.value) looks in 5 s")
                    #expect(context.overflowChanges == first, "nothing landed")
                    // The read comes back: the flip lands, and the context hears of it once.
                    box.read = fullBar()
                    _ = controller.isNativeOverflowActive(on: main)
                    let landed = try await eventually { context.overflowChanges >= first + 1 }
                    #expect(landed, "the flip lands")
                    #expect(context.overflowChanges == first + 1, "told once")
                }
            }
        }
    }

    @Test("A reading after a gap longer than the hold is reported at once", .timeLimit(.minutes(2)))
    func aLateReadingIsReportedAtOnce() {
        var filter = NativeOverflowFilter()
        let start = ContinuousClock.now
        #expect(filter.report(.inactive, at: start) == .inactive)
        #expect(filter.report(.active(controls: [chevron]), at: start + .seconds(3)).isActive)
    }

    @Test("Standing down drops what was kept, answers unknown and tells the context; the presence lists nothing folded", .timeLimit(.minutes(2)))
    func standingDownClears() throws {
        let hider = Hider()
        let context = Context()
        let controller = try controller(context: context, hider: hider)
        let main = try mainDisplay()
        let read = fullBar()
        // The Rebrab Bar open, listing B, at a stand-down: the set goes at once, with no look at the overflow.
        let presence = NativeOverflowPresence()
        context.presence = presence
        presence.refresh(displays: [main]) { _ in true }
        presence.setFoldedForTesting(["com.example.b:B"], on: main)
        NativeOverflowSignals.$barRead.withValue({ .read(read) }) {
            NativeOverflowSignals.withProbe({ _ in .absent }) {
                #expect(controller.isNativeOverflowActive(on: main))
                hider.unavailableReason = "stood down"
                controller.refreshHidingAvailability()
                #expect(controller.overflowObservations.filters.isEmpty)
                #expect(context.resets == 1)
                #expect(presence.folded(on: main).isEmpty, "the open Rebrab Bar lists nothing folded")
                #expect(!controller.isNativeOverflowActive(on: main))
                #expect(context.resets == 1, "told once")
            }
        }
        presence.setFoldedForTesting(["com.example.b:B"], on: main)
        presence.refresh(displays: [main]) { _ in false }
        #expect(presence.folded(on: main).isEmpty, "a display whose overflow went lists nothing folded")
    }

    // MARK: The listing (round 2, items 3 and 4)

    /// A bar read with B's two items, the overflow indicator and the Clock: B1 folded (left of the indicator), B0 drawn.
    private func splitBar(agentPID: Int32 = 1) -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: agentPID, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 2),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 960, y: 0, width: 32, height: 33), ownerPID: 22, bundleID: "com.example.c", childIndex: 3),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 4),
        ])
    }

    @Test("The listing is item by item: a key the overflow holds alone; never a drawn sibling, an unkeyed item, or a shared key", .timeLimit(.minutes(2)))
    func theListingIsItemByItem() {
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.c::C": .real(900)])
        let b0 = item("b", x: 1300, pid: 21, title: "B0"), b1 = item("b", x: 980, pid: 21, title: "B1"), c = item("c", x: 960, pid: 22)
        // B's items have no keys the resolver can pair: neither is listed, though one is folded. C's key is in the overflow.
        let keys: [String: ItemKey] = [c.uniqueIdentifier: ItemKey("status:com.example.c::C")]
        let listed = NativeOverflowSignals.foldedListing([b0, b1, c], snapshot: splitBar(), table: table) { keys[$0.uniqueIdentifier] }
        #expect(listed.map(\.item.title) == ["C"], "the drawn B0 never, the unpaired B1 left out")
        #expect(listed.map(\.match) == [.key(ItemKey("status:com.example.c::C"))])
        // Round 3 live: an unkeyed item that is its process's only one, with the process's only entry folded, is listed
        // by its process; unkeyed C would be too, but not B's two, and not an only item drawn on the bar.
        let byProcess = NativeOverflowSignals.foldedListing([b0, b1, c], snapshot: splitBar(), table: table) { _ in nil }
        #expect(byProcess.map(\.item.title) == ["C"])
        #expect(byProcess.map(\.match) == [.processOnly], "how it was matched is published")
        #expect(NativeOverflowSignals.foldedListing([b1], snapshot: splitBar(), table: table) { _ in nil }.isEmpty,
                "its only Visible item, but the read draws two entries for its process")
        let drawnOnly = item("d", x: 1400, pid: 23)
        var withD = splitBar()
        withD.items.append(DrawnItem(kind: .statusItem, frame: CGRect(x: 1400, y: 0, width: 32, height: 33), ownerPID: 23, childIndex: 5))
        #expect(NativeOverflowSignals.foldedListing([drawnOnly], snapshot: withD, table: table) { _ in nil }.isEmpty, "drawn: not folded")
        // Two items claiming one key: neither is listed.
        let twice = NativeOverflowSignals.foldedListing([b1, c], snapshot: splitBar(), table: table) { _ in ItemKey("status:com.example.c::C") }
        #expect(twice.isEmpty)
    }

    @Test("The listing reads the bar and the table off the main actor, from a cache 600 ms old, and publishes only its display's set", .timeLimit(.minutes(2)))
    func theListingReadsOnlyWhatIsInHand() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "NativeOverflowRoundTwoTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = NativeOverflowWiringTests.ChevronBar()
        let preferences = CountingPreferences(InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(["module:Clock": .real(0), "status:com.example.b::B": .real(900)])],
        ]))
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: bar, requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        // The scan pass's shared read (BarObservation), through the test's reader and table, off the main actor.
        let observation = BarObservation()
        observation.source = { { await BarObservation.readLive(control: control, readsTable: true) } }
        try await BarObservation.$shared.withValue(observation) {
            await observation.refresh()
            let reads = bar.reads
            let main = try mainDisplay()
            let other: CGDirectDisplayID = 0x7FFF_0001
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main, other]) { _ in true }
            let folded = item("b", x: 980, pid: 21), drawn = item("d", x: 1300, pid: 22)
            let task = try #require(presence.list([folded, drawn], store: store))
            await task.value
            #expect(bar.reads == reads, "no bar read: the pass's read is under a second old")
            #expect(preferences.reads >= 1, "the table was read")
            #expect(preferences.mainThreadReads == 0, "never on the main actor")
            #expect(presence.folded(on: main) == [folded.canonicalIdentifier])
            #expect(presence.folded(on: other).isEmpty, "the read doesn't speak for the other display: unknown, nothing listed")
            #expect(presence.isPresent(on: other), "its overflow is still reported")
            // Only the other display overflows: the main display's set goes, and the read lists nothing for the other.
            presence.refresh(displays: [main, other]) { $0 == other }
            #expect(presence.folded(on: main).isEmpty)
            await presence.list([folded, drawn], store: store)?.value
            #expect(presence.folded(on: main).isEmpty && presence.folded(on: other).isEmpty)
            #expect(bar.reads == reads)
        }
    }

    @Test("A listing in flight is dropped by a stand-down, and by a read from a restarted MenuBarAgent", .timeLimit(.minutes(2)))
    func theListingIsInvalidated() async throws {
        let main = try mainDisplay()
        let directory = FileManager.default.temporaryDirectory.appending(path: "NativeOverflowRoundTwoTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.b::B": .real(900)])
        let folded = item("b", x: 980, pid: 21)
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [main]) { _ in true }
        let gate = Counter()
        let full = fullBar()
        try await NativeOverflowSignals.$listingInputs.withValue({ _ in
            while gate.value == 0 { try? await Task.sleep(for: .milliseconds(10)) }
            return (full, table)
        }) {
            let task = try #require(presence.list([folded], store: store))
            presence.invalidate()
            gate.value = 1
            await task.value
            #expect(presence.folded(on: main).isEmpty, "a stand-down while it read: nothing published")
        }
        await NativeOverflowSignals.$listingInputs.withValue({ _ in (full, table) }) {
            await presence.list([folded], store: store)?.value
            #expect(presence.folded(on: main) == [folded.canonicalIdentifier])
        }
    }

    @Test("A read from a restarted MenuBarAgent drops what the controller kept, and the context drops the presence's sets", .timeLimit(.minutes(2)))
    func aRestartedAgentResets() throws {
        let context = Context()
        let presence = NativeOverflowPresence()
        context.presence = presence
        let controller = try controller(context: context)
        let main = try mainDisplay()
        let box = ReadBox()
        box.read = fullBar()
        NativeOverflowSignals.$barRead.withValue({ box.read.map { .read($0) } }) {
            NativeOverflowSignals.withProbe({ _ in .absent }) {
                #expect(controller.isNativeOverflowActive(on: main))
                presence.refresh(displays: [main]) { _ in true }
                presence.setFoldedForTesting(["com.example.b:B"], on: main)
                let resets = context.resets
                var restarted = fullBar()
                restarted.agentPID = 2
                box.read = restarted
                _ = controller.isNativeOverflowActive(on: main)
                #expect(context.resets == resets + 1)
                #expect(presence.folded(on: main).isEmpty)
            }
        }
    }

    /// A table that can't be read.
    private struct RefusingPreferences: PreferenceStore {
        func read(_: String, in _: PreferenceContainer) throws -> PlistValue? {
            throw PreferenceError.synchronizeFailed(domain: "test")
        }

        func write(_: PlistValue?, forKey _: String, in _: PreferenceContainer) throws {
            throw PreferenceError.synchronizeFailed(domain: "test")
        }
    }

    /// Round 3's live check: the Rebrab Bar said "Nothing in Hidden yet." while macOS's overflow showed, because a
    /// listing that couldn't read read as nothing folded.
    @Test("A table read that fails is unknown, never empty: the last set stays, and Hidden doesn't claim to be empty", .timeLimit(.minutes(2)))
    func aFailedTableReadIsUnknown() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "NativeOverflowRoundTwoTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: RefusingPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        store.snapshotCache = (.now, fullBar(), .now)
        #expect(await store.readTableOffMain() == nil, "unknown, not an empty table")
        let main = try mainDisplay()
        let folded = item("b", x: 980, pid: 21)
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [main]) { _ in true }
        #expect(presence.isListingUnknown(on: main), "nothing listed yet")
        await presence.list([folded], store: store)?.value
        #expect(presence.isListingUnknown(on: main))
        #expect(String(localized: ThawBarItems.emptyMessage(for: .hidden, presence: presence, on: main)) == "Can't read the menu bar right now.")
        #expect(String(localized: ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false)) == "Nothing in Hidden yet.")
        // A set listed earlier stays through a failed read, for display only: stale, never Layout's to name or move.
        presence.setFoldedForTesting([folded.canonicalIdentifier], on: main)
        store.snapshotCache = (.now, fullBar(), .now)
        await presence.list([folded], store: store)?.value
        #expect(presence.folded(on: main) == [folded.canonicalIdentifier])
        #expect(presence.keyedMatches(on: main).isEmpty, "not fresh")
        #expect(presence.isListingUnknown(on: main))
        // It ages out after a few failed listings.
        for _ in 1 ..< NativeOverflowPresence.staleLimit {
            store.snapshotCache = (.now, fullBar(), .now)
            await presence.list([folded], store: store)?.value
        }
        #expect(presence.folded(on: main).isEmpty, "aged out")
    }

    // MARK: Round 3's settlement

    /// A table store that counts the reads made on the main thread.
    private final class CountingPreferences: PreferenceStore, @unchecked Sendable {
        let base: InMemoryPreferences
        private let count = OSAllocatedUnfairLock(initialState: (main: 0, all: 0))
        var mainThreadReads: Int { count.withLock { $0.main } }
        var reads: Int { count.withLock { $0.all } }
        init(_ base: InMemoryPreferences) { self.base = base }
        func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
            let onMain = Thread.isMainThread
            count.withLock { $0.all += 1; if onMain { $0.main += 1 } }
            return try base.read(key, in: container)
        }

        func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
            try base.write(value, forKey: key, in: container)
        }
    }

    private func testStore(table: [String: Double] = [:], reader: some BarReading = NativeOverflowWiringTests.ChevronBar()) -> (MechanismPositionStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "NativeOverflowRoundTwoTests-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: reader, requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), directory)
    }

    /// Opus B1 (round 3), as written.
    @Test("A listing that reads the bar but names none of its folded entries doesn't say Hidden is empty", .timeLimit(.minutes(2)))
    func anUnnamedFoldIsNotEmpty() async throws {
        let main = try mainDisplay()
        let directory = FileManager.default.temporaryDirectory.appending(path: "NativeOverflowRoundTwoTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false)
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        let b0 = item("b", x: 1300, pid: 21, title: "B0"), b1 = item("b", x: 980, pid: 21, title: "B1")
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [main]) { _ in true }
        let bar = splitBar(), table = PositionTable(raw: ["module:Clock": .real(0)])
        for items in [[b0, b1], []] { // an ambiguous app, and an inventory not yet published
            await NativeOverflowSignals.$listingInputs.withValue({ _ in (bar, table) }) {
                await presence.list(items, store: store)?.value
            }
            #expect(presence.folded(on: main).isEmpty)
            #expect(!presence.isListingUnknown(on: main))
            #expect(presence.hasUnnamedFolds(on: main))
        }
        #expect(String(localized: ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false, unnamedFolds: true)) != "Nothing in Hidden yet.")
        #expect(String(localized: ThawBarItems.emptyMessage(for: .hidden, presence: presence, on: main)) == "Open the items that don't fit from macOS's » menu.")
    }

    @Test("A display the new read doesn't cover loses its current evidence; its set is kept for display only, then ages out", .timeLimit(.minutes(2)))
    func aReadThatMovesOnDropsTheOldDisplay() async throws {
        let main = try mainDisplay()
        let (store, directory) = testStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folded = item("b", x: 980, pid: 21)
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.b::B": .real(900)])
        let presence = NativeOverflowPresence()
        let other: CGDirectDisplayID = 0x7FFF_0002
        presence.refresh(displays: [main, other]) { _ in true } // both probes active
        let onMain = fullBar()
        await NativeOverflowSignals.$listingInputs.withValue({ _ in (onMain, table) }) {
            await presence.list([folded], store: store)?.value
        }
        #expect(presence.keyedMatches(on: main) == [folded.canonicalIdentifier: ItemKey("status:com.example.b::B")])
        // The next read is of another bar: main's current evidence goes; what it showed is kept, stale, for display only.
        var elsewhere = fullBar()
        elsewhere.barFrame = CGRect(x: 9000, y: 0, width: 1728, height: 33)
        elsewhere.items = elsewhere.items.map { var moved = $0; moved.frame.origin.x += 9000; return moved }
        await NativeOverflowSignals.$listingInputs.withValue({ _ in (elsewhere, table) }) {
            await presence.list([folded], store: store)?.value
        }
        #expect(presence.keyedMatches(on: main).isEmpty, "no longer current")
        #expect(presence.folded(on: main) == [folded.canonicalIdentifier], "kept for display")
        #expect(presence.isListingUnknown(on: main))
        #expect(String(localized: ThawBarItems.emptyMessage(for: .hidden, presence: presence, on: main)) == "Can't read the menu bar right now.")
    }

    @Test("While the first listing runs, the Rebrab Bar shows its loading row; a restart during a suspended read publishes nothing, and a queued re-list still runs", .timeLimit(.minutes(2)))
    func aRestartDuringASuspendedRead() async throws {
        let main = try mainDisplay()
        let (store, directory) = testStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folded = item("b", x: 980, pid: 21)
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.b::B": .real(900)])
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [main]) { _ in true }
        let gate = Counter(), reads = Counter()
        let full = fullBar()
        try await NativeOverflowSignals.$listingInputs.withValue({ _ in
            reads.value += 1
            if reads.value == 1 { while gate.value == 0 { try? await Task.sleep(for: .milliseconds(10)) } }
            return (full, table)
        }) {
            let first = try #require(presence.list([folded], store: store))
            #expect(presence.isListingPending(on: main), "in flight: the loading row")
            #expect(!presence.isListingUnknown(on: main), "not \"Can't read\" yet")
            #expect(presence.list([folded], store: store) == nil, "queued behind the first")
            presence.invalidate() // MenuBarAgent restarted while the read was suspended
            gate.value = 1
            await first.value
            _ = try await eventually { !presence.folded(on: main).isEmpty }
            #expect(reads.value == 2, "the queued re-list ran")
            #expect(presence.folded(on: main) == [folded.canonicalIdentifier], "from the re-list, not the dropped read")
        }
    }

    /// Opus A1 (round 3), as written.
    @Test("A process whose drawn entries' keys disagree with where they're drawn has its pairing in doubt: the drawn item is never listed", .timeLimit(.minutes(2)))
    func aMismatchedPairingIsDoubted() {
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.b::A": .real(2100), "status:com.example.b::B": .real(2000)])
        let a = item("b", x: 1300, pid: 21, title: "A"), b = item("b", x: 980, pid: 21, title: "B")
        let keys = [a.uniqueIdentifier: ItemKey("status:com.example.b::A"), b.uniqueIdentifier: ItemKey("status:com.example.b::B")]
        #expect(NativeOverflowSignals.foldedListing([a, b], snapshot: splitBar(), table: table) { keys[$0.uniqueIdentifier] }.isEmpty, "the drawn A never")
    }

    /// Sol 3 (round 3): B0 and B1 share one table value at the drawn slot, B0 drawn and B1 folded. The resolver's
    /// reversed key order could give B0 the overflow entry; through the real store resolver, B0 is never listed.
    @Test("Two items of one app sharing a table value: the drawn one is never listed as folded, through the real resolver", .timeLimit(.minutes(2)))
    func anEqualValueSiblingIsNeverListed() {
        let (store, directory) = testStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        // A process ID no app has, so the store keys the items by their bundle identifier.
        let pid: pid_t = 999_021
        let b0 = item("b", x: 1300, pid: pid, title: "B0"), b1 = item("b", x: 980, pid: pid, title: "B1")
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.b::B0": .real(250), "status:com.example.b::B1": .real(250)])
        let bar = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: pid, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 32, height: 33), ownerPID: pid, bundleID: "com.example.b", childIndex: 2),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 3),
        ])
        let resolved = ItemResolver.resolve(bar, table: table)
        let listed = NativeOverflowSignals.foldedListing([b0, b1], snapshot: bar, table: table, resolved: resolved) {
            store.resolve($0, in: table, peers: [b0, b1], forWriting: false, snapshot: bar, bar: resolved)
        }
        #expect(!listed.map(\.item.title).contains("B0"), "never the drawn B0")
    }

    @Test("Layout names and moves only its display's fresh keyed matches, never another display's or a process-only one", .timeLimit(.minutes(2)))
    func layoutNamesItsOwnDisplaysKeyedSet() throws {
        let main = try mainDisplay()
        let other: CGDirectDisplayID = 0x7FFF_0003
        let mine = item("m", x: 980), theirs = item("t", x: 990), byProcess = item("p", x: 1000)
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [main, other]) { _ in true }
        presence.setFoldedForTesting([mine.canonicalIdentifier], on: main)
        presence.setFoldedForTesting([theirs.canonicalIdentifier], on: other)
        let keyed = Set(presence.keyedMatches(on: main).keys)
        #expect(LayoutBanner.foldedItems(visibleItems: [mine, theirs, byProcess], folded: keyed).map(\.title) == ["M"])
        #expect(LayoutBanner.namesFolded(visibleItems: [mine, theirs, byProcess], folded: keyed) == [mine.displayName])
        presence.setFoldedForTesting([byProcess.canonicalIdentifier], on: main, match: .processOnly)
        #expect(presence.keyedMatches(on: main).isEmpty, "a process-only match is never Layout's to name or move")
        #expect(presence.folded(on: main) == [byProcess.canonicalIdentifier], "though the Rebrab Bar lists it")
    }

    @Test("Layout's Move to Hidden moves nothing matched by process alone, nor a keyed item whose key changed on the fresh read", .scratchDefaults)
    func moveToHiddenNeedsAFreshKey() async throws {
        let main = try mainDisplay()
        let appState = AppState()
        let item = item("u", x: 980, pid: 41)
        var cache = MenuBarItemCache(displayID: main)
        cache[.visible] = [item]
        appState.itemManager.itemCache = cache
        appState.nativeOverflowPresence.refresh(displays: [main]) { _ in true }
        let moved = Counter()
        appState.nativeOverflowPresence.setFoldedForTesting([item.canonicalIdentifier], on: main, match: .processOnly)
        #expect(OutOfRoomWarning.moveNotDrawnItemsToHidden(appState: appState) { _ in moved.value += 1 } == nil, "nothing to move")
        // Keyed when listed, but the fresh read can't confirm it under the same key: nothing moves.
        appState.nativeOverflowPresence.setFoldedForTesting([item.canonicalIdentifier], on: main, match: .key(ItemKey("status:com.example.u::U")))
        await NativeOverflowSignals.$freshInputs.withValue({ nil }) {
            await OutOfRoomWarning.moveNotDrawnItemsToHidden(appState: appState) { _ in moved.value += 1 }?.value
        }
        #expect(moved.value == 0)
    }

    @Test("A process-only tile's menu offers Open Layout Settings… alone", .timeLimit(.minutes(2)))
    func aProcessOnlyTileHasNoActions() throws {
        let menu = try #require(ThawBarItemView.tileMenu(for: item("p", x: 980), match: .processOnly, appState: nil) {})
        #expect(menu.items.map(\.title) == ["Open Layout Settings…"])
        #expect(ThawBarItemView.tileMenu(for: item("p", x: 980), match: .key(ItemKey("status:com.example.p::P")), appState: nil) {} == nil, "the full menu needs the app")
    }

    /// Sol 1 (round 3): the panel's close suspended, the folded sets dropped meanwhile, and at dispatch the process's
    /// only entry is drawn, a different item now. The tile still counts as folded (foldedOrigin), so it is refused, and
    /// nothing is pressed. Since no press reaches a folded item on macOS 27, no read is taken for it either.
    @Test("A folded tile's click is refused at dispatch, even after the folded sets were dropped; no read, nothing pressed", .scratchDefaults)
    func aFoldedTileClickIsRefusedAtDispatch() async throws {
        let main = try mainDisplay()
        let (store, directory) = testStore(table: ["module:Clock": 0, "status:com.example.b::B": 900])
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let tile = item("b", x: 980, pid: 21)
        manager.itemCache[.visible] = [tile]
        // At dispatch, the process's only entry is drawn on the bar.
        let drawnNow = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.b::B": .real(900)])
        let presses = Counter(), freshReads = Counter(), closed = Counter()
        await NativeOverflowSignals.$freshInputs.withValue({
            freshReads.value += 1
            return (store, drawnNow, table)
        }) {
            await ConcealedPress.$folded.withValue([]) { // the folded sets were dropped while the panel closed
                await ConcealedPress.$own.withValue({ _ in presses.value += 1; return true }) {
                    await ConcealedPress.$hosted.withValue({ _ in presses.value += 1; return true }) {
                        let outcome = await ThawBarItemView.performClick(
                            item: tile, button: .left, displayID: main, foldedOrigin: true, itemManager: manager
                        ) {
                            try? await Task.sleep(for: .milliseconds(50)) // the panel's close, suspended
                            closed.value += 1
                        }
                        #expect(closed.value == 1)
                        #expect(outcome == .activationFailed)
                        #expect(freshReads.value == 0, "refused at dispatch, before any read")
                        #expect(presses.value == 0, "nothing pressed")
                    }
                }
            }
        }
    }

    @Test("A cold reveal with neither an overflow answer nor usable capacity counts as overflowing, so the Rebrab Bar opens", .timeLimit(.minutes(2)))
    func aColdRevealOpensThePanel() {
        let known = MenuBarCapacitySnapshot.revealOverflows(totalItemsWidth: 10, availableWidth: 500, answer: .unknown)
        #expect(!known, "capacity known: it decides")
        #expect(MenuBarCapacitySnapshot.revealOverflows(totalItemsWidth: 10, availableWidth: nil, answer: .unknown), "cold: the panel")
        #expect(!MenuBarCapacitySnapshot.revealOverflows(totalItemsWidth: 10, availableWidth: nil, answer: .inactive), "an answer, no capacity: inline")
        #expect(!MenuBarCapacitySnapshot.revealOverflows(totalItemsWidth: 10, availableWidth: nil, answer: nil), "no controller: as before")
        // The reveal's capacity takes the cached application menu frame, never a fresh Accessibility query.
        if let screen = NSScreen.main {
            #expect(MenuBarCapacitySnapshot.capture(on: screen, items: [], cachedGeometryOnly: true).applicationMenuFrame == screen.cachedApplicationMenuFrame())
        }
    }

    // MARK: The Rebrab Bar click (round 1, item 4; round 2, item 5)

    @Test("A press needs positive identity: no sibling in the inventory, and at most one entry for the process in the bar read", .timeLimit(.minutes(2)))
    func thePressNeedsIdentity() {
        let one = item("a", x: 1000, pid: 300), first = item("b", x: 1030, pid: 301), second = item("c", x: 1060, pid: 301)
        let pid = { (item: MenuBarItem) in item.sourcePID ?? item.ownerPID }
        let read = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 300, childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 302, childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 32, height: 33), ownerPID: 302, childIndex: 2),
        ])
        #expect(HostedPressRule.hasPositiveIdentity(one, among: [one, first, second], pid: pid, read: read))
        #expect(!HostedPressRule.hasPositiveIdentity(second, among: [one, first, second], pid: pid, read: read), "a sibling in the inventory")
        #expect(!HostedPressRule.hasPositiveIdentity(one, among: [one], pid: pid, read: nil), "no read: nothing known")
        // The inventory lost the sibling, but the bar read draws two entries for the process.
        let lone = item("e", x: 980, pid: 302)
        #expect(!HostedPressRule.hasPositiveIdentity(lone, among: [lone], pid: pid, read: read))
        let folded: Set<String> = [one.canonicalIdentifier, second.canonicalIdentifier]
        // Every folded tile says to open it from macOS's menu, positive identity or not: no press reaches a folded item on
        // macOS 27 (live, 29 Nov).
        #expect(HostedPressRule.overflowMenuNote(for: second, folded: folded) == "Open it from macOS's » menu")
        #expect(HostedPressRule.overflowMenuNote(for: one, folded: folded) == "Open it from macOS's » menu", "positive identity, folded")
        #expect(HostedPressRule.overflowMenuNote(for: first, folded: folded) == nil, "not folded")
    }

    /// Round 3: the listing's process rule is for listing only. An item it lists as its process's only Visible item may
    /// still have a sibling elsewhere (Hidden, say), so a press checks the whole inventory itself.
    @Test("A tile listed only by its process can't be pressed on that alone: the press checks the whole inventory", .scratchDefaults)
    func theProcessRuleNeverFeedsAPress() async {
        let visible = item("v", x: 980, pid: 31), hiddenSibling = item("v", x: 900, pid: 31, title: "H")
        let read = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 31, childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
        let listed = NativeOverflowSignals.foldedListing([visible], snapshot: read, table: PositionTable(raw: [:])) { _ in nil }
        #expect(listed.map(\.item.title) == ["V"], "listed by its process")
        let manager = MenuBarItemManager(barSettling: BarSettling())
        manager.itemCache[.visible] = [visible]
        manager.itemCache[.hidden] = [hiddenSibling]
        let presses = Counter()
        await NativeOverflowSignals.$lastRead.withValue({ read }) {
            await ConcealedPress.$folded.withValue([visible.canonicalIdentifier]) {
                await ConcealedPress.$own.withValue({ _ in presses.value += 1; return true }) {
                    await ConcealedPress.$hosted.withValue({ _ in presses.value += 1; return true }) {
                        #expect(await manager.refusesFoldedClick(visible))
                        #expect(await !manager.pressConcealedItemInPlaceOutcome(visible, authorization: .unconstrained()).didReact)
                        #expect(presses.value == 0)
                    }
                }
            }
        }
    }

    /// Round 2's council: a folded tile's owner press matched by position, a right click's menu, or a reveal and click
    /// that falls back to the app's only drawn item could all land on its drawn sibling.
    @Test("A click on a folded item of an app with another item is refused before any method, and neither press runs, even when the inventory lost the sibling", .scratchDefaults)
    func aFoldedTileNeverPressesItsSibling() async {
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let drawnA = item("b", x: 1300, pid: 21, title: "A"), foldedB = item("b", x: 980, pid: 21, title: "B")
        manager.itemCache[.visible] = [drawnA, foldedB]
        let presses = Counter()
        let read = splitBar()
        await NativeOverflowSignals.$lastRead.withValue({ read }) {
            await ConcealedPress.$folded.withValue([foldedB.canonicalIdentifier]) {
                await ConcealedPress.$own.withValue({ _ in presses.value += 1; return true }) {
                    await ConcealedPress.$hosted.withValue({ _ in presses.value += 1; return true }) {
                        #expect(await manager.refusesFoldedClick(foldedB), "refused at the click's entry, before any method")
                        #expect(await !manager.refusesFoldedClick(drawnA), "a drawn item isn't folded")
                        #expect(await !manager.pressConcealedItemInPlaceOutcome(foldedB, authorization: .unconstrained()).didReact)
                        #expect(await !manager.pressConcealedItemInPlaceOutcome(foldedB, method: .showMenuInPlace, authorization: .unconstrained()).didReact)
                        #expect(presses.value == 0, "nothing pressed")
                        // The inventory without A: the read still draws two entries for the process.
                        manager.itemCache[.visible] = [foldedB]
                        #expect(await manager.refusesFoldedClick(foldedB))
                        #expect(presses.value == 0, "a missing sibling doesn't make the press safe")
                    }
                }
            }
        }
    }

    @Test("Every folded tile is refused before any method, a clean keyed match with positive identity included: no read, no press", .scratchDefaults)
    func everyFoldedTileIsRefused() async {
        // Live (03:44-03:46Z, 29 Nov): a folded single-item fixture, keyed on the fresh read with positive identity, passed
        // the old gate, and no press landed: MenuBarAgent's extras bar holds no third-party entry, and the folded app has no
        // extras bar of its own.
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let folded = item("b", x: 980, pid: 21, title: "B"), drawn = item("d", x: 1300, pid: 23, title: "D")
        manager.itemCache[.visible] = [folded, drawn]
        let reads = Counter(), presses = Counter()
        await NativeOverflowSignals.$freshInputs.withValue({ reads.value += 1; return nil }) {
            await ConcealedPress.$own.withValue({ _ in presses.value += 1; return true }) {
                await ConcealedPress.$hosted.withValue({ _ in presses.value += 1; return true }) {
                    await ConcealedPress.$folded.withValue([folded.canonicalIdentifier]) {
                        #expect(await manager.refusesFoldedClick(folded))
                        #expect(await !manager.refusesFoldedClick(drawn), "not folded")
                    }
                    #expect(await manager.refusesFoldedClick(drawn, foldedOrigin: true), "listed as folded when the tile was drawn")
                }
            }
        }
        #expect(reads.value == 0, "refused before any read")
        #expect(presses.value == 0, "nothing pressed")
    }

    @Test("A folded tile is never opened as a drawn Visible item at its frame, which lies under macOS's »", .scratchDefaults)
    func aFoldedTileIsNeverClickedAtItsFrame() {
        // Live (02:45-02:48Z, 29 Nov): a folded tile that passed the click gate, in Visible and missing from the not-shown
        // set, took the drawn path's real mouse down and up at its folded frame, by the ».
        #expect(MenuBarItemManager.opensAtItsFrame(section: .visible, isEffectivelyConcealed: false, isNotShown: false, isFolded: false), "a drawn Visible item")
        #expect(!MenuBarItemManager.opensAtItsFrame(section: .visible, isEffectivelyConcealed: false, isNotShown: false, isFolded: true), "folded")
        #expect(!MenuBarItemManager.opensAtItsFrame(section: .visible, isEffectivelyConcealed: false, isNotShown: true, isFolded: false))
        #expect(!MenuBarItemManager.opensAtItsFrame(section: .visible, isEffectivelyConcealed: true, isNotShown: false, isFolded: false))
        #expect(!MenuBarItemManager.opensAtItsFrame(section: .hidden, isEffectivelyConcealed: false, isNotShown: false, isFolded: false))
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let folded = item("b", x: 980, pid: 21, title: "B")
        #expect(manager.isFoldedTile(folded, foldedOrigin: true), "opened from the folded list")
        ConcealedPress.$folded.withValue([folded.canonicalIdentifier]) {
            #expect(manager.isFoldedTile(folded), "in a display's folded set")
        }
        ConcealedPress.$folded.withValue([]) {
            #expect(!manager.isFoldedTile(folded))
        }
    }

    // MARK: Moved from NativeOverflowWiringTests: they share the controller's static observations, so they run in this
    // serialized suite.

    @Test("The controller answers from the bar read on its display and from the probe elsewhere", .timeLimit(.minutes(2)))
    func theControllerAnswers() throws {
        let controller = RebrabSectionController(context: nil, hider: Hider(), defaults: UserDefaults(suiteName: "NativeOverflowWiringTests-\(UUID())")!, ownBundleIDs: [])
        let read = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
        ])
        // Display IDs no other test uses: the controller's filter is kept per display.
        let main = CGMainDisplayID()
        let other: CGDirectDisplayID = 0x5EED_0001
        try #require(CGDisplayBounds(main).contains(CGPoint(x: read.barFrame?.midX ?? 0, y: 1)), "the main display holds the bar's middle")
        NativeOverflowSignals.$barRead.withValue({ .read(read) }) {
            NativeOverflowSignals.withProbe({ $0 == other ? .present([CGRect(x: 3000, y: 0, width: 18, height: 24)]) : .absent }) {
                #expect(controller.isNativeOverflowActive(on: main))
                #expect(controller.nativeOverflowControlBounds(on: main) == [chevron])
                // An unknown display's bounds are empty: the read doesn't speak for it, and the probe does.
                #expect(controller.isNativeOverflowActive(on: other))
                #expect(controller.nativeOverflowControlBounds(on: other) == [CGRect(x: 3000, y: 0, width: 18, height: 24)])
            }
        }
        // #306 (T-d): with no cached read, a newer read of the main display's bar that disagrees with a display's memo
        // overrides it only where the read covers that display, by the display's own bounds. A display no other test uses.
        let third: CGDirectDisplayID = 0x5EED_0002
        let memoAt = ContinuousClock.now
        let newer = NativeOverflowSignals.StampedRead(snapshot: read, startedAt: memoAt, endedAt: memoAt + .seconds(1))
        NativeOverflowSignals.$barRead.withValue({ nil }) {
            NativeOverflowSignals.$lastStampedRead.withValue({ newer }) {
                NativeOverflowSignals.$probe.withValue({ _ in (.absent, memoAt) }) {
                    NativeOverflowSignals.$warm.withValue({ _ in /* Nothing is read. */ }) {
                        #expect(controller.filteredOverflowState(on: third) == .inactive, "the read doesn't cover it: its memo answers")
                    }
                }
            }
        }
    }

    /// Seen live (#76, session 1): the probe's memo was cold and nothing had read the bar lately, so the controller said
    /// there was no overflow while the chevron was drawn. Round 2: the main-actor look reads only the cache, and starts
    /// one read off the main actor when the cache has nothing; the answer follows that read.
    @Test("With no recent bar read and a cold probe memo, the controller reads the bar once off the main actor and sees the overflow", .timeLimit(.minutes(2)))
    func theControllerWarmsWhenNothingIsCached() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "NativeOverflowWiringTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = NativeOverflowWiringTests.ChevronBar()
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: bar, requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        #expect(store.cachedOverflowRead() == nil, "nothing has read the bar yet")
        let defaults = try #require(UserDefaults(suiteName: "NativeOverflowWiringTests-read-\(UUID())"))
        let controller = RebrabSectionController(context: nil, hider: Hider(), defaults: defaults, ownBundleIDs: [])
        let main = CGMainDisplayID()
        try #require(CGDisplayBounds(main).contains(CGPoint(x: 864, y: 1)), "the main display holds the bar's middle")
        try await NativeOverflowSignals.$barRead.withValue({ store.cachedOverflowRead() }) {
            try await NativeOverflowSignals.withProbe({ _ in nil }) {
                try await NativeOverflowSignals.$warm.withValue({ _ in await store.warmBarRead() }) {
                    #expect(!controller.isNativeOverflowActive(on: main), "nothing known yet, and no read on the main actor")
                    let sawIt = try await eventually { controller.isNativeOverflowActive(on: main) }
                    #expect(sawIt)
                    #expect(controller.nativeOverflowControlBounds(on: main) == [CGRect(x: 995, y: 1, width: 18, height: 30)])
                    #expect(bar.reads == 1, "one read, off the main actor, then the cache")
                }
            }
        }
    }
}
