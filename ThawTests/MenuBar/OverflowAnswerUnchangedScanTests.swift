//
//  OverflowAnswerUnchangedScanTests.swift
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
import Testing
@testable import Thaw

/// #293: a quit app's items leave the item cache by a purge, not a publication, so every later scan of that bar finds the
/// cache unchanged. Only publication asked macOS's overflow again, so Layout's out-of-room warning, the Rebrab Bar's
/// folded rows and a concealed click's folded set kept the answer from before the quit until some scan changed the cache.
/// An unchanged scan now asks again for the answer alone; it lists nothing unless the answer changes.
/// On a scratch store: the item manager writes Defaults.
@MainActor
@Suite("An unchanged scan asks macOS's overflow again (#293)", .serialized, .scratchDefaults)
struct OverflowAnswerUnchangedScanTests {
    @MainActor
    private final class Hider: SectionHiding {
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

    /// Counts what the controller tells the app; the app's own context would then refresh the presence and list.
    @MainActor
    private final class Context: SectionControlContext {
        var liveItems: [MenuBarItem] = []
        var savedSectionOrder: [String: [String]] = [:]
        var tempShowInterval: TimeInterval = 1
        var overflowChanges = 0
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

        func nativeOverflowWasReset() { /* Not asked here. */ }
    }

    private let suites = ScratchSuites(prefix: "OverflowAnswerUnchangedScan")

    private static let hidden = MenuBarItem(
        tag: .hiddenControlItem,
        windowID: 9,
        ownerPID: 501,
        sourcePID: 501,
        bounds: CGRect(x: 1500, y: 4.5, width: 2, height: 24),
        title: ControlItemIdentifier.hidden.rawValue,
        isOnScreen: true
    )

    /// The item of the app that quits.
    private static let quitting = MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("com.example.quit"), title: "Q", instanceIndex: 0),
        windowID: 31,
        ownerPID: 31,
        sourcePID: 31,
        bounds: CGRect(x: 1100, y: 0, width: 32, height: 24),
        title: "Q",
        isOnScreen: true
    )

    /// macOS's » showing: an app's item left of it, folded.
    private func fullBar() -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(
                kind: .overflowIndicator,
                frame: CGRect(x: 995, y: 1, width: 18, height: 30),
                ownerPID: 1,
                identifier: ItemResolver.overflowIndicatorIdentifier,
                childIndex: 1
            ),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
    }

    /// The bar once another app quit: room again, no ».
    private func roomyBar() -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 1),
        ])
    }

    private func controller(context: Context) throws -> RebrabSectionController {
        RebrabSectionController(context: context, hider: Hider(), defaults: suites.store(), ownBundleIDs: ["com.rebrab"])
    }

    private func mainDisplay() throws -> CGDirectDisplayID {
        let main = CGMainDisplayID()
        try #require(CGDisplayBounds(main).contains(CGPoint(x: 864, y: 1)), "the main display holds the bar's middle")
        return main
    }

    /// The signals a look reads, set by the test between scans.
    @MainActor
    private final class Signals {
        /// The store's cached bar read; nil when there is none.
        var read: MenuBarSnapshot?
        /// The chevron probe's memo; nil when it is cold.
        var probe: NativeOverflowReading? = .absent
        /// Warms started (none runs: the override only counts).
        var warmed = 0
        /// Listings that read the bar and the table (each fails, so nothing is published).
        var listed = 0
    }

    /// A test's world: a controller and presence installed for the item manager, the quitting app's item in its cache, the
    /// overflow published as active with a folded set listed.
    private struct World {
        let context: Context
        let controller: RebrabSectionController
        let presence: NativeOverflowPresence
        let manager: MenuBarItemManager
        let main: CGDirectDisplayID
    }

    private func world() throws -> World {
        let context = Context()
        let main = try mainDisplay()
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        var cache = MenuBarItemManager.ItemCache(displayID: main)
        cache[.visible] = [Self.quitting]
        manager.itemCache = cache
        return try World(context: context, controller: controller(context: context), presence: NativeOverflowPresence(), manager: manager, main: main)
    }

    /// Runs body in world's controller and presence, with the overflow published active and a folded set listed.
    private func whileActive(_ world: World, _ signals: Signals, _ body: () async throws -> Void) async throws {
        signals.read = fullBar()
        try await RulesController.$override.withValue(.init(controller: world.controller, presence: world.presence)) {
            try await withSignals(signals) {
                publish(world.presence, world.controller)
                try #require(world.presence.isPresent(on: world.main), "macOS's » shows")
                world.presence.setFoldedForTesting(["com.example.b:B"], on: world.main)
                try await body()
            }
        }
    }

    @Test(
        "After a quit the purge took out of the cache, an unchanged scan asks again: the overflow goes, and its folded set with it",
        arguments: [true, false]
    )
    func anUnchangedScanAfterAQuitAsksAgain(observationOnly: Bool) async throws {
        let world = try world()
        let signals = Signals()
        try await whileActive(world, signals) {
            let told = world.context.overflowChanges
            // The app that took the room quits, and the purge takes its item out of the cache at once. The store's cached
            // read (up to a second old) is still the one from before the quit: a look then reads the » that was.
            #expect(world.manager.purgeItems(ownedBy: 31, bundleIdentifier: "com.example.quit"))
            #expect(world.presence.isPresent(on: world.main), "the answer from before the quit stands")
            // The scan after the quit reads a bar with room; its cache is unchanged, since the purge took the items.
            signals.read = roomyBar()
            scanUnchanged(world.manager, on: world.main, observationOnly: observationOnly)
            let landed = try await eventually { world.context.overflowChanges == told + 1 }
            #expect(landed, "the look started the hold, which landed on its own: the app's context lists again")
            scanUnchanged(world.manager, on: world.main, observationOnly: observationOnly)
            #expect(!world.presence.isPresent(on: world.main), "Layout's items pill and the Rebrab Bar's folded rows go")
            #expect(world.presence.allFolded.isEmpty, "a concealed click no longer reads the folded set from before the quit")
            #expect(world.presence.folded(on: world.main).isEmpty)
            #expect(world.presence.listings[world.main] == nil, "the display's listing goes with its answer")
        }
    }

    @Test("An observation-only scan that changes the cache asks the overflow again as it publishes")
    func anObservationOnlyScanAsksAgain() async throws {
        let world = try world()
        let signals = Signals()
        try await whileActive(world, signals) {
            let told = world.context.overflowChanges
            signals.read = roomyBar()
            world.manager.finishObservationOnlyScan()
            #expect(world.manager.publishedCacheAwaitsFullScan, "the full pass is still owed to the next complete scan")
            let landed = try await eventually { world.context.overflowChanges == told + 1 }
            #expect(landed, "the look started the hold, which landed on its own")
            world.manager.finishObservationOnlyScan()
            #expect(!world.presence.isPresent(on: world.main))
        }
    }

    @Test("An unchanged scan while the overflow stays active flips nothing and starts no listing")
    func aSteadyActiveScanListsNothing() async throws {
        let world = try world()
        let signals = Signals()
        try await whileActive(world, signals) {
            let answers = world.presence.answers, listings = world.presence.listings, told = world.context.overflowChanges
            // Scans close together, then one after a gap longer than the hold.
            for _ in 0 ..< 4 {
                scanUnchanged(world.manager, on: world.main)
                try await Task.sleep(for: .milliseconds(100))
            }
            try await Task.sleep(for: NativeOverflowFilter.hold + .milliseconds(400))
            scanUnchanged(world.manager, on: world.main)
            #expect(world.presence.isPresent(on: world.main))
            #expect(world.presence.answers == answers, "the answer stands")
            #expect(world.context.overflowChanges == told, "no change, so the app's context doesn't refresh and list")
            #expect(!world.presence.isListing)
            #expect(signals.listed == 0, "no listing read the bar or the table")
            #expect(world.presence.listings == listings, "the folded set stands as listed")
        }
    }

    @Test("Another app quits while the overflow stays active: no change is told and nothing is listed")
    func aQuitWhileTheOverflowStaysActiveListsNothing() async throws {
        let world = try world()
        let signals = Signals()
        try await whileActive(world, signals) {
            let answers = world.presence.answers, listings = world.presence.listings, told = world.context.overflowChanges
            #expect(world.manager.purgeItems(ownedBy: 31, bundleIdentifier: "com.example.quit"))
            // The bar is still full after the quit: the » stays.
            scanUnchanged(world.manager, on: world.main)
            try await Task.sleep(for: NativeOverflowFilter.hold + .milliseconds(400))
            scanUnchanged(world.manager, on: world.main)
            #expect(world.presence.isPresent(on: world.main))
            #expect(world.presence.answers == answers)
            #expect(world.context.overflowChanges == told)
            #expect(signals.listed == 0)
            #expect(world.presence.listings == listings)
        }
    }

    @Test("While the bar can't be read, unchanged scans keep the answer: an unknown reading never turns it inactive")
    func anUnchangedScanWhileTheBarCantBeReadKeepsTheAnswer() async throws {
        let world = try world()
        let signals = Signals()
        try await whileActive(world, signals) {
            let answers = world.presence.answers, listings = world.presence.listings, told = world.context.overflowChanges
            signals.read = nil
            signals.probe = .unavailable
            scanUnchanged(world.manager, on: world.main)
            try await Task.sleep(for: NativeOverflowFilter.hold + .milliseconds(400))
            scanUnchanged(world.manager, on: world.main)
            #expect(world.presence.isPresent(on: world.main), "unknown keeps the active answer")
            #expect(world.presence.answers == answers)
            #expect(world.presence.listings == listings)
            #expect(world.context.overflowChanges == told, "nothing is told")
        }
    }

    @Test("Steady scans with the probe's memo cold warm at most once a warm interval, and list nothing")
    func steadyScansWarmAtABoundedRate() async throws {
        let world = try world()
        let signals = Signals()
        try await whileActive(world, signals) {
            signals.probe = nil
            let told = world.context.overflowChanges
            let start = ContinuousClock.now, span = RebrabSectionController.warmInterval * 2.5
            while start.duration(to: .now) < span {
                scanUnchanged(world.manager, on: world.main)
                try await Task.sleep(for: .milliseconds(50))
            }
            // At most one warm per interval per display (the main display; any other connected display is looked at too).
            let displays = NSScreen.screens.count
            #expect(signals.warmed <= 3 * displays, "\(signals.warmed) warms in 2.5 intervals over \(displays) display(s)")
            #expect(signals.listed == 0)
            #expect(world.context.overflowChanges == told)
            #expect(world.presence.isPresent(on: world.main))
        }
    }
}

/// The signals, the wait and the two kinds of pass the tests drive.
extension OverflowAnswerUnchangedScanTests {
    /// Runs body with the looks and listings reading signals, and no real warm or listing.
    private func withSignals(_ signals: Signals, _ body: () async throws -> Void) async throws {
        let barRead: @MainActor @Sendable () -> MechanismPositionStore.CachedBarRead? = { signals.read.map { .read($0) } }
        let probe: @MainActor @Sendable (CGDirectDisplayID) -> NativeOverflowReading? = { _ in signals.probe }
        let warm: @MainActor @Sendable (CGDirectDisplayID) async -> Void = { _ in signals.warmed += 1 }
        let listingInputs: @MainActor @Sendable (MechanismPositionStore) async -> (MenuBarSnapshot, PositionTable)? = { _ in
            signals.listed += 1
            return nil
        }
        try await NativeOverflowSignals.$barRead.withValue(barRead) {
            try await NativeOverflowSignals.withProbe(probe) {
                try await NativeOverflowSignals.$warm.withValue(warm) {
                    try await NativeOverflowSignals.$listingInputs.withValue(listingInputs) {
                        try await body()
                    }
                }
            }
        }
    }

    /// Whether condition held within five seconds, polled every 50 ms.
    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// The answer as a publication asks for it (finishPublishedCache), so each test's start doesn't depend on the unchanged path.
    private func publish(_ presence: NativeOverflowPresence, _ controller: RebrabSectionController) {
        presence.refresh(displays: Set(NSScreen.screens.map(\.displayID)), from: controller)
    }

    /// A scan whose cache equals the published one, as a scan after a purge is. Partial (observation-only) or complete.
    private func scanUnchanged(_ manager: MenuBarItemManager, on display: CGDirectDisplayID, observationOnly: Bool = true) {
        manager.finishUnchangedCache(
            .init(controlItems: ControlItemPair(hidden: Self.hidden, alwaysHidden: nil), displayID: display),
            running: RunningApplicationSnapshot(processIDs: [], bundleIdentifiers: []),
            observationOnly: observationOnly
        )
    }
}
