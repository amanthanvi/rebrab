//
//  ClockActivationHitTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

@Suite(.scratchDefaults)
struct ClockActivationHitTests {
    @MainActor
    @Test("The taps follow Native hiding only once the manager has its app state, and leave them down without an engine")
    func followerNeedsAppState() async throws {
        let appState = AppState()
        let manager = appState.hidEventManager
        #expect(manager.nativeHidingFollower().isEmpty)

        manager.appState = appState
        let follower = manager.nativeHidingFollower()
        #expect(follower.count == 1)
        // The first value arrives a turn later and brings the taps in line: no engine, so they stay down.
        for _ in 0 ..< 20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(manager.activeTaps.existing(.clockActivation)?.isEnabled != true)
        #expect(manager.activeTaps.existing(.notificationCenterHotkey)?.isEnabled != true)
        follower.forEach { $0.cancel() }
    }

    @Test("The bridge taps are only possible with a real engine and Native hiding off")
    func bridgeNeedsTheStandardMethod() {
        #expect(ClockBridgeAvailability.isPossible(engineIsOperational: true, nativeHidingActive: false))
        #expect(!ClockBridgeAvailability.isPossible(engineIsOperational: true, nativeHidingActive: true))
        #expect(!ClockBridgeAvailability.isPossible(engineIsOperational: false, nativeHidingActive: false))
    }

    @Test("A fullscreen Space keeps its Clock band only on a display with a notch")
    func fullscreenBandNeedsANotch() {
        #expect(ClockBridgeAvailability.hasClockBand(showsFullscreenSpace: false, hasNotch: false))
        #expect(ClockBridgeAvailability.hasClockBand(showsFullscreenSpace: false, hasNotch: true))
        #expect(ClockBridgeAvailability.hasClockBand(showsFullscreenSpace: true, hasNotch: true))
        #expect(!ClockBridgeAvailability.hasClockBand(showsFullscreenSpace: true, hasNotch: false))
    }

    @Test("The shortcut tap is up for a bridge with a shortcut, or while a key it swallowed is still held")
    func hotkeyTapNeedsTheBridge() {
        #expect(ClockBridgeAvailability.wantsHotkeyTap(canBridge: true, hasHotkeys: true, hasHeldKeys: false))
        #expect(!ClockBridgeAvailability.wantsHotkeyTap(canBridge: true, hasHotkeys: false, hasHeldKeys: false))
        #expect(!ClockBridgeAvailability.wantsHotkeyTap(canBridge: false, hasHotkeys: true, hasHeldKeys: false))
        #expect(ClockBridgeAvailability.wantsHotkeyTap(canBridge: false, hasHotkeys: false, hasHeldKeys: true))
    }

    @MainActor
    @Test("Without a bridge the system shortcuts are not read")
    func noBridgeReadsNoShortcuts() {
        let appState = AppState()
        let manager = appState.hidEventManager
        manager.appState = appState
        manager.synchronizeNotificationCenterHotkeyTap()
        #expect(manager.notificationCenterHotkeys.isEmpty, "A read would hold at least the default Fn-N")
        #expect(manager.activeTaps.existing(.notificationCenterHotkey)?.isEnabled != true)
    }

    private let bands = [
        CGRect(x: 0, y: 0, width: 1470, height: 40),
        CGRect(x: -1920, y: -200, width: 1920, height: 24),
    ]

    private func clock(bounds: CGRect) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "Clock", instanceIndex: 0),
            windowID: 1,
            ownerPID: 100,
            sourcePID: 100,
            bounds: bounds,
            title: "Clock",
            isOnScreen: true
        )
    }

    @MainActor
    @Test("With the shortcut off, a physical Clock click opens the panel once and restores concealment")
    func disabledShortcutKeepsClockClick() async throws {
        let app = AppState()
        let controller = RecordingSectionController()
        controller.bridgesClockActivation = true
        app.menuBarManager.sectionController = controller
        let item = clock(bounds: CGRect(x: 1370, y: 6, width: 100, height: 24))
        controller.itemSections[item.uniqueIdentifier] = .visible
        app.itemManager.itemCache[.visible] = [item]
        let taps = HIDActiveTaps(isTrusted: { true }, factory: { _, _ in
            EventTap(label: "test-clock", types: [.leftMouseDown], location: .sessionEventTap, placement: .headInsertEventTap, option: .defaultTap, opensPort: false) { _, event in event }
        })
        let manager = HIDEventManager(configuration: AppSettings(), factory: { _, _ in NullEventMonitor() }, activeTaps: taps)
        manager.appState = app
        manager.startAll()
        defer { manager.stopAll() }
        manager.clockMenuBarBands = bands
        manager.updateNotificationCenterHotkeys(SystemNotificationCenterHotkey.shortcuts(from: ["162": ["enabled": false]]))
        #expect(manager.notificationCenterHotkeys.isEmpty)
        var posted: [[CGEvent]] = []
        var outcomes: [NotificationCenterActivation.Outcome] = []
        taps.postNotificationCenterEvents = { posted.append($0) }
        manager.notificationCenterActivation = NotificationCenterActivation(
            activate: { [weak manager] in await manager?.performNotificationCenterActivation($0, pause: { _ in }) },
            panelPresenting: { posted.count == 1 },
            report: { outcomes.append($0) }
        )
        let point = CGPoint(x: 1420, y: 0)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
            event.flags = []
            #expect(manager.handleClockActivationTap(event) == nil)
        }
        await manager.notificationCenterActivation.waitUntilIdle()
        #expect(posted.count == 1)
        let replay = try #require(posted.first)
        #expect(replay.map(\.type) == [.leftMouseDown, .leftMouseUp])
        for event in replay {
            #expect(event.location == point && NotificationCenterEventReplay.isReplay(event))
            #expect(manager.handleClockActivationTap(event) === event)
        }
        #expect(outcomes == [.panelOpened])
        #expect(controller.clockBridgeBegins == 1 && controller.clockBridgeEnds == 1)
        #expect(app.itemManager.notificationCenterLayoutHold.isSettling)
    }

    @Test("Clicks below the menu bar never assemble the Clock inventory")
    func skipsOffBarInventory() {
        var reads = 0
        func inventory() -> [MenuBarItem] {
            reads += 1
            return [clock(bounds: CGRect(x: 1370, y: 0, width: 100, height: 25))]
        }
        for y in 41 ... 500 {
            _ = HIDEventManager.systemClockItem(at: CGPoint(x: 1420, y: y), in: inventory(), menuBarBands: bands)
        }
        #expect(reads == 0)
        let item = HIDEventManager.systemClockItem(at: CGPoint(x: 1420, y: 20), in: inventory(), menuBarBands: bands)
        #expect(item != nil && reads == 1)
    }

    @Test("An oversized AX clock frame cannot steal clicks below either menu bar")
    func clickBelowBarPassesThrough() {
        let item = clock(bounds: CGRect(x: 1370, y: 0, width: 100, height: 80))
        for point in [CGPoint(x: 1420, y: 45), CGPoint(x: -50, y: -171)] {
            #expect(HIDEventManager.systemClockItem(at: point, in: [item], menuBarBands: bands) == nil)
        }
    }

    @Test("A clock hit returns a frame clipped to its own display's bar")
    func clockBoundsAreClipped() {
        let item = clock(bounds: CGRect(x: 1370, y: 0, width: 100, height: 80))
        let hit = HIDEventManager.systemClockItem(at: CGPoint(x: 1420, y: 20), in: [item], menuBarBands: bands)
        #expect(hit?.bounds == CGRect(x: 1370, y: 0, width: 100, height: 40))
    }

    @Test("A mirrored clock uses the target display's origin and menu bar height")
    func mirroredClockUsesTargetBand() {
        let item = clock(bounds: CGRect(x: 1370, y: 0, width: 100, height: 40))
        let hit = HIDEventManager.systemClockItem(at: CGPoint(x: -50, y: -188), in: [item], menuBarBands: bands)
        #expect(hit?.tag == item.tag)
        #expect(hit?.bounds == CGRect(x: -100, y: -200, width: 100, height: 24))
    }

    @Test("The top edge belongs to the local clock, even when its reported frame is inset")
    func topEdgeUsesThisDisplaysClock() {
        let wide = clock(bounds: CGRect(x: 1300, y: 6, width: 170, height: 24))
        let narrow = clock(bounds: CGRect(x: -64, y: -197, width: 64, height: 18))
        let target = CGPoint(x: -55, y: -200)
        let hit = HIDEventManager.systemClockItem(at: target, in: [wide, narrow], menuBarBands: bands)
        #expect(hit?.bounds == CGRect(x: -64, y: -200, width: 64, height: 24))
        let primary = HIDEventManager.systemClockItem(at: CGPoint(x: 1300, y: 0), in: [narrow, wide], menuBarBands: bands)
        #expect(primary?.bounds == CGRect(x: 1300, y: 0, width: 170, height: 40))
    }

    @Test("A wider clock on another screen cannot take a neighbor's top-edge click")
    func noMirroredHitOutsideLocalClock() {
        let wide = clock(bounds: CGRect(x: 1300, y: 6, width: 170, height: 24))
        let narrow = clock(bounds: CGRect(x: -64, y: -197, width: 64, height: 18))
        for point in [CGPoint(x: -65, y: -200), CGPoint(x: -65, y: -190), CGPoint(x: -55, y: -176)] {
            #expect(HIDEventManager.systemClockItem(at: point, in: [wide, narrow], menuBarBands: bands) == nil)
        }
    }

    @Test("A parked clock cannot seed a mirrored hit target")
    func parkedClockIsIgnored() {
        let item = clock(bounds: CGRect(x: 1370, y: 1000, width: 100, height: 40))
        #expect(HIDEventManager.systemClockItem(at: CGPoint(x: -50, y: -188), in: [item], menuBarBands: bands) == nil)
    }
}
