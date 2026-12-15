//
//  NotchEarsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import NotchIsland
import Testing
@testable import Thaw

/// S2's glue: overflow keyed off the reserved right ear, the reveal exclusion, the left ear's
/// settle and the Floating Capsule ordered out while a hidden section shows.
@MainActor
@Suite(.serialized, .scratchDefaults, .enabled(if: NSScreen.screens.first != nil))
struct NotchEarsTests {
    private let suiteName = "NotchEarsTests.\(UUID().uuidString)"

    private var store: UserDefaults {
        UserDefaults(suiteName: suiteName)!
    }

    /// Far off every display, so the windows the suite makes never draw where anyone sees them.
    private static let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)
    private static let metrics = NotchScreenMetrics(
        screenFrame: frame,
        notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32)
    )

    private static var screen: NSScreen {
        NSScreen.screens[0]
    }

    /// Reads a scripted sequence of frames, then the last one for ever.
    private final class Reads {
        var frames: [CGRect?]
        var count = 0
        init(_ frames: [CGRect?]) {
            self.frames = frames
        }

        func next() -> CGRect? {
            defer { count += 1 }
            return frames.isEmpty ? nil : frames[min(count, frames.count - 1)]
        }
    }

    private static let xcode = CGRect(x: 0, y: 0, width: 900, height: 24)
    private static let finder = CGRect(x: 0, y: 0, width: 300, height: 24)

    private func frames(_ reads: Reads, reflows: Bool = true) -> NotchMenuFrames {
        NotchMenuFrames(read: { _ in reads.next() }, reflows: { _ in reflows }, sleep: { _ in await Task.yield() })
    }

    private func waitForSettle(_ frames: NotchMenuFrames) async {
        for _ in 0 ..< 200 where frames.isSettling(Self.screen) {
            await Task.yield()
        }
    }

    private func launch(menuFrames: NotchMenuFrames = NotchMenuFrames(read: { _ in nil })) -> (NotchSuiteController, AppState) {
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        let controller = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [],
            markerWait: {},
            screens: { [IslandScreen(displayID: 1, screen: Self.screen, metrics: Self.metrics, barHeight: 38)] },
            menuFrames: menuFrames,
            usesSystemPermissions: false
        )
        let appState = AppState()
        controller.performSetup(with: appState)
        return (controller, appState)
    }

    private func cleanUp(_ controller: NotchSuiteController) {
        controller.prepareForTermination()
        store.removePersistentDomain(forName: suiteName)
    }

    private func reservedCG(earWidth: CGFloat) -> CGRect {
        IslandGeometry.coreGraphicsRect(
            IslandGeometry.reservedRightEar(Self.metrics, earWidth: earWidth),
            mainScreenHeight: NSScreen.screens[0].frame.height
        )
    }

    @Test("Overflow keys off the reserved right ear: live activity never changes it, the ear width and the switch do")
    func overflowKeysOffTheReservation() throws {
        let (controller, _) = launch()
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        #expect(controller.reservedBounds(on: 1) == [reservedCG(earWidth: 34)])
        #expect(controller.lastReservation == [reservedCG(earWidth: 34)], "The item manager was asked to balance for it")
        // Play and pause: an activity in the right ear, then none. The reservation stays put.
        island.update(arbitration: Arbitration(placements: [
            Placement(activity: ActivityID(module: "test", key: "demo"), surface: "notch-1", lane: .trailing),
        ]))
        #expect(controller.reservedBounds(on: 1) == [reservedCG(earWidth: 34)])
        #expect(controller.followsItems, "A drawn right ear follows the items")
        island.update(arbitration: .empty)
        #expect(controller.reservedBounds(on: 1) == [reservedCG(earWidth: 34)])
        #expect(!controller.followsItems, "Idle, the item cache's walks cost the shell nothing")
        #expect(controller.reservedBounds(on: 2).isEmpty, "No reservation on a display without the Island")
        controller.settings.earWidth = 60
        #expect(controller.reservedBounds(on: 1) == [reservedCG(earWidth: 60)])
        #expect(controller.lastReservation == [reservedCG(earWidth: 60)])
        controller.settings.isEnabled = false
        #expect(controller.reservedBounds(on: 1).isEmpty)
        #expect(controller.lastReservation.isEmpty)
    }

    @Test("Reveals ignore the notch, the reserved ear and the drawn ears, through HIDEventManager's one provider")
    func revealExclusion() throws {
        let (controller, appState) = launch()
        defer { cleanUp(controller) }
        let rects = appState.hidEventManager.revealExclusion()
        let ear = IslandGeometry.reservedRightEar(Self.metrics, earWidth: 34)
        #expect(rects == [Self.metrics.notch, ear])
        #expect(RevealExclusion.contains(CGPoint(x: ear.midX, y: ear.midY), in: rects))
        #expect(RevealExclusion.contains(CGPoint(x: ear.midX, y: ear.maxY), in: rects), "The screen's top row counts")
        #expect(!RevealExclusion.contains(CGPoint(x: ear.maxX + 5, y: ear.midY), in: rects))
        // A drawn compact ear joins the exclusion.
        controller.island?.update(arbitration: Arbitration(placements: [
            Placement(activity: ActivityID(module: "test", key: "demo"), surface: "notch-1", lane: .trailing),
        ]))
        let compact = IslandGeometry.compactFrame(Self.metrics, earWidth: 34, showsLeftEar: false)
        #expect(appState.hidEventManager.revealExclusion().contains(compact))
        // The descender keeps clear of the same rects.
        #expect(!NotchPanelController.isClear(compact.insetBy(dx: -4, dy: -4), of: rects + [compact]))
        #expect(NotchPanelController.isClear(compact.offsetBy(dx: 400, dy: 0), of: rects + [compact]))
        controller.settings.isEnabled = false
        #expect(appState.hidEventManager.revealExclusion().isEmpty)
    }

    @Test("The settle agrees three times after a change, at most ten reads; another display reads once")
    func settleSteps() async {
        var settle = ApplicationMenuFrameSettle()
        #expect(settle.observe(Self.xcode) == .changed(Self.xcode))
        #expect(settle.observe(Self.finder) == .changed(Self.finder))
        #expect(settle.observe(nil) == .unchanged)
        #expect(settle.observe(Self.finder) == .unchanged)
        #expect(settle.observe(Self.finder) == .unchanged)
        #expect(settle.observe(Self.finder) == .settled(Self.finder))
        let flapping = Reads([Self.xcode, Self.finder, Self.xcode, Self.finder, Self.xcode, Self.finder, Self.xcode, Self.finder, Self.xcode, Self.finder, Self.xcode])
        let none = await ApplicationMenuFrameSettle.run(readsOnce: false, read: { flapping.next() }, sleep: { _ in })
        #expect(none == nil, "A frame that never agrees is unknown")
        #expect(flapping.count == ApplicationMenuFrameSettle.maximumReads)
        let once = Reads([Self.xcode, Self.finder])
        let first = await ApplicationMenuFrameSettle.run(readsOnce: true, read: { once.next() }, sleep: { _ in })
        #expect(first == Self.xcode)
        #expect(once.count == 1)
    }

    @Test("Switching from Xcode to Finder grows the left ear only after the settle; the pill keeps its place till then")
    func leftEarAfterTheSettle() async {
        let reads = Reads([Self.xcode])
        let menuFrames = frames(reads)
        var changes = 0
        menuFrames.onChange = { changes += 1 }
        let screen = Self.screen
        let notch = NotchScreenMetrics(
            screenFrame: screen.frame,
            notch: CGRect(x: screen.frame.minX + 600, y: screen.frame.maxY - 32, width: 180, height: 32)
        )
        func fits() -> Bool {
            IslandGeometry.leftEarFits(applicationMenuFrame: menuFrames.leftEarFrame(for: screen), metrics: notch, earWidth: 34)
        }
        // Xcode is in front and settled: its menus run past the left ear.
        menuFrames.settle([screen])
        await waitForSettle(menuFrames)
        #expect(menuFrames.leftEarFrame(for: screen) == Self.xcode)
        #expect(!fits())
        // Finder activates; macOS still reports Xcode's menus for a moment.
        reads.frames = [Self.xcode, Self.xcode, Self.finder]
        reads.count = 0
        menuFrames.settle([screen])
        #expect(menuFrames.leftEarFrame(for: screen) == nil, "During the settle the left ear trusts no frame")
        #expect(menuFrames.capsuleFrame(for: screen) == Self.xcode, "The pill moves only after the settle")
        menuFrames.recheck(screen)
        #expect(menuFrames.isSettling(screen), "A hover recheck leaves a running settle to decide")
        await waitForSettle(menuFrames)
        #expect(menuFrames.leftEarFrame(for: screen) == Self.finder)
        #expect(fits())
        #expect(reads.count >= 6, "Three agreeing reads after Finder's first")
        // Hovering the ear re-reads past the cache; menus that grew take the ear back.
        let before = changes
        reads.frames = [Self.xcode]
        reads.count = 0
        menuFrames.recheck(screen)
        #expect(menuFrames.leftEarFrame(for: screen) == Self.xcode)
        #expect(changes == before + 1)
        #expect(!fits())
    }

    @Test("Switching to longer menus takes the capsule's room back at once; more room waits for the settle")
    func capsuleRoomShrinksAtOnce() async {
        let reads = Reads([Self.finder])
        let menuFrames = frames(reads)
        let screen = Self.screen
        menuFrames.settle([screen])
        await waitForSettle(menuFrames)
        #expect(menuFrames.capsuleFrame(for: screen) == Self.finder)
        // To Xcode: the first read already shows the longer menus.
        reads.frames = [Self.xcode]
        reads.count = 0
        menuFrames.settle([screen])
        for _ in 0 ..< 50 where reads.count == 0 {
            await Task.yield()
        }
        #expect(menuFrames.isSettling(screen))
        #expect(menuFrames.capsuleFrame(for: screen) == Self.xcode, "The pill leaves the incoming menus before the settle ends")
        await waitForSettle(menuFrames)
        // Back to Finder: the room grows only after the settle.
        reads.frames = [Self.finder]
        reads.count = 0
        menuFrames.settle([screen])
        for _ in 0 ..< 50 where reads.count == 0 {
            await Task.yield()
        }
        #expect(menuFrames.capsuleFrame(for: screen) == Self.xcode)
        await waitForSettle(menuFrames)
        #expect(menuFrames.capsuleFrame(for: screen) == Self.finder)
    }

    /// Holds the settle's one-second retry wait until the test lets it go; other waits yield.
    @MainActor
    private final class RetryGate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        var waiting: Int {
            waiters.count
        }

        func sleep(_ duration: Duration) async {
            guard duration == .seconds(1) else {
                await Task.yield()
                return
            }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    private func waitForRetry(_ gate: RetryGate) async {
        for _ in 0 ..< 500 where gate.waiting == 0 {
            await Task.yield()
        }
    }

    @Test("Stopping the suite during a settle's retry wait cancels the retry: no reads, no change")
    func resetCancelsTheRetry() async {
        let reads = Reads([nil])
        let gate = RetryGate()
        let menuFrames = NotchMenuFrames(read: { _ in reads.next() }, reflows: { _ in true }, sleep: { await gate.sleep($0) })
        var changes = 0
        menuFrames.onChange = { changes += 1 }
        menuFrames.settle([Self.screen])
        await waitForRetry(gate)
        #expect(gate.waiting == 1, "A settle that never agreed waits to retry")
        #expect(menuFrames.isSettling(Self.screen), "The wait belongs to the settle, so it can be cancelled")
        let readsBefore = reads.count, changesBefore = changes
        menuFrames.reset()
        gate.release()
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(reads.count == readsBefore, "No AX read after the suite stopped")
        #expect(changes == changesBefore)
        #expect(!menuFrames.isSettling(Self.screen))
    }

    @Test("A newer settle that finishes during the retry wait isn't blanked by the stale retry")
    func newerSettleBeatsTheRetry() async {
        let reads = Reads([nil])
        let gate = RetryGate()
        let menuFrames = NotchMenuFrames(read: { _ in reads.next() }, reflows: { _ in true }, sleep: { await gate.sleep($0) })
        menuFrames.settle([Self.screen])
        await waitForRetry(gate)
        // The app switches again and this time the menus settle.
        reads.frames = [Self.finder]
        reads.count = 0
        menuFrames.settle([Self.screen])
        await waitForSettle(menuFrames)
        #expect(menuFrames.leftEarFrame(for: Self.screen) == Self.finder)
        // Were the stale retry to run now, it would read nothing and blank the frame.
        reads.frames = [nil]
        gate.release()
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(menuFrames.leftEarFrame(for: Self.screen) == Self.finder)
    }

    private static func barItem(_ tag: MenuBarItemTag, x: CGFloat, width: CGFloat = 24, y: CGFloat = 4, onScreen: Bool = true) -> MenuBarItem {
        MenuBarItem(tag: tag, windowID: 1, ownerPID: 999_993, sourcePID: 999_993, bounds: CGRect(x: x, y: y, width: width, height: 24), title: tag.title, isOnScreen: onScreen)
    }

    @Test("The first item skips system clones, a collapsed divider and parked items, but not the chevron")
    func firstItemSkipsPhantoms() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let real = Self.barItem(MenuBarItemTag(namespace: .string("com.example.app"), title: "Item-0", instanceIndex: 0), x: 900)
        let visibleControl = Self.barItem(.visibleControlItem, x: 1000)
        let clone = Self.barItem(MenuBarItemTag(namespace: .string("com.example.clone"), title: "System Status Item Clone", instanceIndex: 0), x: 500)
        let divider = Self.barItem(.hiddenControlItem, x: 600, width: 1)
        let parked = Self.barItem(MenuBarItemTag(namespace: .string("com.example.parked"), title: "Item-0", instanceIndex: 0), x: 700, y: 1400)
        let offScreen = Self.barItem(MenuBarItemTag(namespace: .string("com.example.gone"), title: "Item-0", instanceIndex: 0), x: 650, onScreen: false)
        let items = [real, visibleControl, clone, divider, parked, offScreen]
        #expect(NotchSuiteController.firstItemMinX(items, display: display, from: 0, screens: [display]) == 900)
        #expect(NotchSuiteController.firstItemMinX(items, display: display, from: 950, screens: [display]) == 1000)
        let chevron = Self.barItem(MenuBarItemTag(namespace: .menuBarAgent, title: MenuBarItemTag.nativeOverflowControlAXAttributeTitle, instanceIndex: 0), x: 850, width: 18)
        #expect(chevron.isNativeOverflowControl, "A real chevron")
        #expect(NotchSuiteController.firstItemMinX(items + [chevron], display: display, from: 0, screens: [display]) == 850)
        #expect(NotchSuiteController.firstItemMinX(items, display: display.offsetBy(dx: 1440, dy: 0), from: 0, screens: [display]) == nil)
        // A chevron the walk stripped still counts, from the AX provider's bounds.
        #expect(NotchSuiteController.firstItemMinX(items, chevrons: [CGRect(x: 820, y: 4, width: 18, height: 24)], display: display, from: 0, screens: [display]) == 820)
        #expect(NotchSuiteController.firstItemMinX(items, chevrons: [CGRect(x: 2000, y: 4, width: 18, height: 24)], display: display, from: 0, screens: [display]) == 900, "Another display's chevron doesn't")
    }

    @Test("A capsule the items crowd out waits for them and comes back when they clear; one the menus keep out doesn't wait")
    func capsuleWaitsOnlyForItems() throws {
        defer { store.removePersistentDomain(forName: suiteName) }
        let screen = Self.screen
        let menus = Reads([CGRect(x: screen.frame.minX, y: screen.frame.maxY - 24, width: 200, height: 24)])
        let menuFrames = NotchMenuFrames(read: { _ in menus.next() })
        menuFrames.recheck(screen)
        let settings = NotchSettings(store: store)
        settings.displayChoice = .every
        settings.showsWithoutNotch = true
        let controller = NotchSuiteController(settings: settings, safeMode: NotchSafeMode(store: store), modules: [], menuFrames: menuFrames, usesSystemPermissions: false)
        let appState = AppState()
        // The suite stays off: nothing draws.
        controller.performSetup(with: appState)
        #expect(!controller.isRunning)
        let cg = CGDisplayBounds(screen.displayID)
        let crowding = Self.barItem(MenuBarItemTag(namespace: .string("com.example.app"), title: "Item-0", instanceIndex: 0), x: cg.minX + 240, y: cg.minY + 4)
        appState.itemManager.onScreenItemSnapshot.update([crowding])
        #expect(!controller.islandScreens(forcesCapsule: true, hidesCapsule: false).contains { $0.displayID == screen.displayID && $0.isCapsule })
        #expect(controller.capsuleWaitsForRoom, "The item is what keeps it out")
        #expect(NotchSuiteController.refreshesScreensForItems(hasCapsule: false, capsuleWaitsForRoom: true), "So a walk re-reads the screens")
        appState.itemManager.onScreenItemSnapshot.update([])
        let back = controller.islandScreens(forcesCapsule: true, hidesCapsule: false)
        #expect(back.contains { $0.displayID == screen.displayID && $0.isCapsule }, "The item cleared: the capsule is back")
        #expect(!controller.capsuleWaitsForRoom)
        // Menus that fill the bar keep it out whatever the items do: nothing to wait for.
        menus.frames = [CGRect(x: screen.frame.minX, y: screen.frame.maxY - 24, width: screen.frame.width - 10, height: 24)]
        menuFrames.recheck(screen)
        appState.itemManager.onScreenItemSnapshot.update([crowding])
        _ = controller.islandScreens(forcesCapsule: true, hidesCapsule: false)
        #expect(!controller.capsuleWaitsForRoom)
        #expect(!NotchSuiteController.refreshesScreensForItems(hasCapsule: false, capsuleWaitsForRoom: false))
        controller.prepareForTermination()
    }

    @Test("A screen other than the main one waits for agreeing reads too (reads injected for this Mac's one screen)")
    func everyScreenSettles() async {
        let reads = Reads([Self.xcode, Self.finder])
        // The default: every screen settles, as each display's bar shows the app in front.
        let menuFrames = NotchMenuFrames(read: { _ in reads.next() }, sleep: { _ in await Task.yield() })
        menuFrames.settle([Self.screen])
        await waitForSettle(menuFrames)
        #expect(menuFrames.leftEarFrame(for: Self.screen) == Self.finder, "Not the first read, the outgoing app's")
        #expect(reads.count >= 5)
    }

    @Test("With the suite running, a capsule crowded out by an item returns when the walk's snapshot clears")
    func waitingCapsuleReturnsThroughTheObserver() async throws {
        let screen = Self.screen
        let menus = CGRect(x: screen.frame.minX, y: screen.frame.maxY - 24, width: 200, height: 24)
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        // One display whatever the Mac has: the main one, standing in for a notchless one.
        settings.displayChoice = .preferNotch
        settings.showsWithoutNotch = true
        let controller = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [],
            markerWait: {},
            menuFrames: NotchMenuFrames(read: { _ in menus }, sleep: { _ in await Task.yield() }),
            usesSystemPermissions: false
        )
        // Every display stands in for a notchless one, its frame moved off every display, so the
        // pill this test makes draws nowhere.
        controller.forcesCapsule = true
        controller.islandScreenFrame = { $0.frame.offsetBy(dx: 0, dy: -40000) }
        let appState = AppState()
        let cg = CGDisplayBounds(screen.displayID)
        let crowding = Self.barItem(MenuBarItemTag(namespace: .string("com.example.app"), title: "Item-0", instanceIndex: 0), x: cg.minX + 240, y: cg.minY + 4)
        appState.itemManager.onScreenItemSnapshot.update([crowding])
        let itemsBefore = appState.itemManager.managedItems
        controller.performSetup(with: appState)
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        for _ in 0 ..< 200 where !controller.capsuleWaitsForRoom {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.capsuleWaitsForRoom, "Once the menus settle, the item is what keeps it out")
        #expect(!island.hasCapsule)
        #expect(controller.followsItems)
        // The walk finds the item gone; the cache's items don't change.
        appState.itemManager.onScreenItemSnapshot.update([])
        #expect(appState.itemManager.managedItems == itemsBefore)
        // Observations delivers on a later turn of the main actor; wait up to 2 s for it.
        for _ in 0 ..< 200 where !island.hasCapsule {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(island.hasCapsule, "The observer re-read the screens, and the capsule is back")
        #expect(!controller.capsuleWaitsForRoom)
        #expect(island.excludedRects.allSatisfy { $0.maxY < -30000 }, "Nothing was drawn on a live display")
    }

    @Test("Moving items rechecks the cached menus while a capsule waits for room")
    func waitingCapsuleRereadsMenusWhenItemsMove() async throws {
        let screen = Self.screen
        let cg = CGDisplayBounds(screen.displayID)
        let menus = CGRect(x: screen.frame.minX, y: screen.frame.maxY - 24, width: 200, height: 24)
        let reads = Reads([menus])
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        settings.displayChoice = .preferNotch
        settings.showsWithoutNotch = true
        let menuFrames = frames(reads)
        let controller = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [],
            markerWait: {},
            menuFrames: menuFrames,
            usesSystemPermissions: false
        )
        controller.forcesCapsule = true
        controller.islandScreenFrame = { $0.frame.offsetBy(dx: 0, dy: -40000) }
        let appState = AppState()
        let tag = MenuBarItemTag(namespace: .string("com.example.app"), title: "Item-0", instanceIndex: 0)
        appState.itemManager.onScreenItemSnapshot.update([Self.barItem(tag, x: cg.minX + 240, y: cg.minY + 4)])
        controller.performSetup(with: appState)
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        island.visibility = { _ in .shown }
        await waitForSettle(menuFrames)
        for _ in 0 ..< 200 where !controller.capsuleWaitsForRoom {
            try? await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(controller.capsuleWaitsForRoom)
        #expect(!island.hasCapsule)
        #expect(menuFrames.capsuleFrame(for: screen) == menus)

        reads.frames = [CGRect(x: menus.minX, y: menus.minY, width: 100, height: menus.height)]
        // The movement still leaves too little room with the old menu frame.
        appState.itemManager.onScreenItemSnapshot.update([Self.barItem(tag, x: cg.minX + 250, y: cg.minY + 4)])
        for _ in 0 ..< 200 where !island.hasCapsule {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(island.hasCapsule)
        #expect(menuFrames.capsuleFrame(for: screen)?.width == 100)
    }

    @Test("A waiting capsule keeps trying through a missing menu frame")
    func waitingCapsuleKeepsBackstopsWhenMenuFrameIsMissing() async throws {
        let screen = Self.screen
        let crowded = CGRect(x: screen.frame.minX, y: screen.frame.maxY - 24, width: screen.frame.width, height: 24)
        let reads = Reads([crowded])
        let menuFrames = frames(reads, reflows: false)
        let settings = NotchSettings(store: store)
        settings.displayChoice = .preferNotch
        settings.showsWithoutNotch = true
        let controller = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [],
            menuFrames: menuFrames,
            usesSystemPermissions: false
        )
        defer {
            menuFrames.reset()
            store.removePersistentDomain(forName: suiteName)
        }
        controller.islandScreenFrame = { $0.frame.offsetBy(dx: 0, dy: -40000) }
        menuFrames.settle([screen])
        await waitForSettle(menuFrames)
        try #require(menuFrames.capsuleFrame(for: screen) == crowded)
        #expect(!controller.islandScreens(forcesCapsule: true).contains { $0.displayID == screen.displayID })
        #expect(controller.waitingCapsuleScreens.contains(screen))

        reads.frames = [nil]
        menuFrames.recheck(screen)
        #expect(menuFrames.capsuleFrame(for: screen) == nil)
        #expect(!controller.islandScreens(forcesCapsule: true).contains { $0.displayID == screen.displayID })
        #expect(controller.waitingCapsuleScreens.contains(screen), "the backstops still have a screen to read")

        #expect(!controller.islandScreens(forcesCapsule: true, hidesCapsule: true).contains { $0.displayID == screen.displayID })
        #expect(!controller.islandScreens(forcesCapsule: true, hidesCapsule: false).contains { $0.displayID == screen.displayID })
        #expect(controller.waitingCapsuleScreens.contains(screen), "closing the revealed section restores menu-frame recovery")

        reads.frames = [CGRect(x: crowded.minX, y: crowded.minY, width: 100, height: crowded.height)]
        controller.waitingCapsuleScreens.forEach(menuFrames.recheck)
        #expect(controller.islandScreens(forcesCapsule: true).contains { $0.displayID == screen.displayID })
        #expect(!controller.waitingCapsuleScreens.contains(screen))
    }

    @Test("Following turning on with the snapshot already cleared still brings the capsule back")
    func followingAndClearingInOneTurn() async throws {
        let screen = Self.screen
        let menus = CGRect(x: screen.frame.minX, y: screen.frame.maxY - 24, width: 200, height: 24)
        let known = Reads([nil])
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        settings.displayChoice = .preferNotch
        settings.showsWithoutNotch = true
        let menuFrames = NotchMenuFrames(read: { _ in known.next() }, sleep: { _ in await Task.yield() })
        let controller = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [],
            markerWait: {},
            menuFrames: menuFrames,
            usesSystemPermissions: false
        )
        controller.forcesCapsule = true
        controller.islandScreenFrame = { $0.frame.offsetBy(dx: 0, dy: -40000) }
        let appState = AppState()
        let cg = CGDisplayBounds(screen.displayID)
        let crowding = Self.barItem(MenuBarItemTag(namespace: .string("com.example.app"), title: "Item-0", instanceIndex: 0), x: cg.minX + 240, y: cg.minY + 4)
        appState.itemManager.onScreenItemSnapshot.update([crowding])
        controller.performSetup(with: appState)
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        // The menus are unknown at first, so nothing follows the items and the observer sees nil.
        for _ in 0 ..< 200 where menuFrames.isSettling(screen) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!controller.followsItems)
        // In one turn: the menus become known, the item crowds the capsule out, so following turns
        // on, and the walk clears.
        known.frames = [menus]
        menuFrames.recheck(screen)
        #expect(controller.capsuleWaitsForRoom)
        #expect(controller.followsItems)
        appState.itemManager.onScreenItemSnapshot.update([])
        for _ in 0 ..< 200 where !island.hasCapsule {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(island.hasCapsule, "The observer refreshed though it last saw no items")
    }

    @Test("The left ear reads the settled frame through the Island")
    func islandReadsTheSettledFrame() async throws {
        let reads = Reads([Self.finder])
        let (controller, _) = launch(menuFrames: frames(reads))
        defer { cleanUp(controller) }
        await waitForSettle(controller.menuFrames)
        #expect(controller.island?.applicationMenuFrame(Self.screen) == Self.finder)
    }

    @Test("The Floating Capsule is ordered out while a hidden section shows")
    func capsuleOrderedOutForHiddenSection() async throws {
        let screen = Self.screen
        let menus = CGRect(x: screen.frame.minX, y: screen.frame.maxY - 24, width: 200, height: 24)
        let menuFrames = NotchMenuFrames(read: { _ in menus })
        menuFrames.recheck(screen)
        let settings = NotchSettings(store: store)
        defer { store.removePersistentDomain(forName: suiteName) }
        settings.displayChoice = .every
        settings.showsWithoutNotch = true
        let controller = NotchSuiteController(settings: settings, safeMode: NotchSafeMode(store: store), modules: [], menuFrames: menuFrames, usesSystemPermissions: false)
        let shown = controller.islandScreens(forcesCapsule: true, hidesCapsule: false)
        let capsule = try #require(shown.first { $0.displayID == screen.displayID })
        #expect(capsule.isCapsule)
        #expect(capsule.metrics.notch.minX >= menus.maxX + IslandGeometry.capsuleMargin)
        if let notch = screen.frameOfNotch {
            #expect(!capsule.metrics.notch.intersects(notch), "Standing in for a notchless display, the pill keeps off the notch")
        }
        let hidden = controller.islandScreens(forcesCapsule: true, hidesCapsule: true)
        #expect(!hidden.contains { $0.isCapsule })
        settings.showsWithoutNotch = false
        #expect(!controller.islandScreens(forcesCapsule: true, hidesCapsule: false).contains { $0.isCapsule })
    }
}
