//
//  NotificationCenterTapRevocationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import MenuBarModel
import NotchCore
import Testing
@testable import Thaw

/// Stand-down concealment restoration, bounded owed-press teardown, independent final-send
/// trust enforcement, and tap enable/cache gates (wringer 04#1.4, RC7, Opus R17).
@MainActor
@Suite("Notification Center tap revocation and replay bounds", .serialized, .scratchDefaults)
struct NotificationCenterTapRevocationTests {
    @Test("Stand-down restores prepared concealment immediately, swallows owed mouse-up without replaying, and posts zero events")
    func standDownRestoresConcealmentAndSwallowsOwedMouseUp() async throws {
        let rig = TapRig(trusted: true)
        let clockTap = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        var restored = 0
        rig.manager.notificationCenterInput.beginClockPress(at: CGPoint(x: 1450, y: 12), bounds: CGRect(x: 1400, y: 0, width: 100, height: 24))
        rig.manager.notificationCenterActivation.prepareLease(
            begin: { .acquired },
            restore: { restored += 1 }
        )

        rig.trust.value = false
        rig.manager.standDownActiveTaps(cause: "test revoke")

        #expect(restored == 1, "stand-down must immediately cancel NotificationCenterActivation and restore concealment")
        #expect(!clockTap.invalidated, "Clock tap stays briefly for the owed mouse-up")

        let drag = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: CGPoint(x: 1451, y: 12), mouseButton: .left))
        #expect(clockTap.handler(drag) == nil, "owed drag while stood down is swallowed")

        let up = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: 1450, y: 12), mouseButton: .left))
        #expect(clockTap.handler(up) == nil, "owed mouse-up while stood down is swallowed with its swallowed press (RC7)")
        #expect(rig.postedEventBatches.isEmpty, "stood-down Clock mouse-up must never post replayed events")
        #expect(!rig.manager.notificationCenterInput.hasClockPress)

        for _ in 0 ..< 100 where !clockTap.invalidated {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(clockTap.invalidated)
        #expect(rig.taps.existing(.clockActivation) == nil)
    }

    @Test("Owed-press deadline tears down the tap even after stopAll pauses health checks, and an old timer never touches a rebuilt tap")
    func owedPressDeadlineSurvivesStopAllAndIgnoresRebuiltTap() async throws {
        let rig = TapRig(trusted: true)
        let firstSleep = ManualSleepGate()
        defer { firstSleep.resume() }
        rig.taps.owedClockSleep = { _ in try await firstSleep.wait() }

        let firstClock = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        rig.manager.notificationCenterInput.beginClockPress(at: .zero, bounds: CGRect(x: -5, y: -5, width: 10, height: 10))
        rig.trust.value = false
        rig.manager.standDownActiveTaps(cause: "test revoke")
        for _ in 0 ..< 20 where !firstSleep.isWaiting { await Task.yield() }
        #expect(firstSleep.isWaiting, "stand-down must schedule the owed-press deadline task")
        // Pausing the health check via stopAll must NOT cancel or extend the owed-press deadline.
        rig.manager.stopAll()
        #expect(!firstClock.invalidated)

        firstSleep.resume()
        for _ in 0 ..< 100 where !firstClock.invalidated {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(firstClock.invalidated, "scheduled deadline must tear down owed tap without a health check")
        #expect(!rig.manager.notificationCenterInput.hasClockPress)

        // Second scenario: stand down with owed tap A, regain trust and rebuild tap B, then stand down a SECOND press
        // on tap B before A's stale timer wakes (Sol mutation note: proves the press token protects a newer stood-down press too).
        let secondSleep = ManualSleepGate()
        defer { secondSleep.resume() }
        rig.taps.owedClockSleep = { _ in await secondSleep.waitUncancellable() }
        rig.trust.value = true
        rig.manager.rebuildActiveTaps(cause: "test regain")
        let tapA = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        rig.manager.notificationCenterInput.beginClockPress(at: .zero, bounds: CGRect(x: -5, y: -5, width: 10, height: 10))
        rig.trust.value = false
        rig.manager.standDownActiveTaps(cause: "test revoke 2")
        let staleToken = try #require(rig.taps.owedClockPressToken)
        for _ in 0 ..< 10 where !secondSleep.isWaiting { await Task.yield() }

        // Regain trust and create a brand-new Clock tap B; start a fresh press on B and stand it down with its own deadline.
        let thirdSleep = ManualSleepGate()
        defer { thirdSleep.resume() }
        rig.taps.owedClockSleep = { _ in try await thirdSleep.wait() }
        rig.trust.value = true
        rig.manager.rebuildActiveTaps(cause: "test regain 2")
        let tapB = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        #expect(tapA.invalidated && tapB !== tapA && !tapB.invalidated)
        let up = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: .zero, mouseButton: .left))
        #expect(tapB.handler(up) == nil)
        rig.manager.notificationCenterInput.beginClockPress(at: CGPoint(x: 1, y: 1), bounds: CGRect(x: -5, y: -5, width: 10, height: 10))
        rig.trust.value = false
        rig.manager.standDownActiveTaps(cause: "test revoke 3")
        for _ in 0 ..< 10 where !thirdSleep.isWaiting { await Task.yield() }

        // Waking A's stale timer while B is stood down must NOT touch B or B's owed press.
        secondSleep.resume()
        rig.manager.expireOwedClockPress(token: staleToken)
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(!tapB.invalidated, "stale deadline task must never tear down a newer stood-down Clock tap")
        #expect(rig.taps.existing(.clockActivation) === tapB)
        #expect(rig.manager.notificationCenterInput.hasClockPress, "stale deadline must not discard a newer owed press")
        thirdSleep.resume()
        for _ in 0 ..< 100 where !tapB.invalidated {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(tapB.invalidated)
    }

    private func makeClockRig(trusted: Bool) -> (TapRig, AppState, RecordingSectionController, CGPoint) {
        let rig = TapRig(trusted: trusted)
        let appState = AppState()
        let controller = RecordingSectionController()
        controller.bridgesClockActivation = true
        appState.menuBarManager.sectionController = controller
        let clockBounds = CGRect(x: 1400, y: 0, width: 100, height: 24)
        let clockItem = MenuBarItem(
            tag: MenuBarItemTag(namespace: .controlCenter, title: "Clock", instanceIndex: 0),
            windowID: 9001,
            ownerPID: 10,
            sourcePID: 10,
            bounds: clockBounds,
            title: "Clock",
            isOnScreen: true
        )
        controller.itemSections[clockItem.uniqueIdentifier] = .visible
        appState.itemManager.itemCache[.visible] = [clockItem]
        rig.manager.appState = appState
        rig.manager.clockMenuBarBands = [CGRect(x: 0, y: 0, width: 1512, height: 24)]
        rig.manager.startAll()
        return (rig, appState, controller, CGPoint(x: 1450, y: 12))
    }

    private func mouse(_ type: CGEventType, _ point: CGPoint, flags: CGEventFlags = []) throws -> CGEvent {
        let event = try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
        event.flags = flags
        return event
    }

    @Test("Modified Clock presses pass to macOS. A cancelled plain click never shows the bar")
    func cancelledClockClicks() async throws {
        let (rig, app, controller, point) = makeClockRig(trusted: true)
        defer { rig.manager.stopAll() }
        let tap = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        for flag in [CGEventFlags.maskControl, .maskCommand, .maskShift, .maskAlternate, .maskSecondaryFn] {
            let down = try mouse(.leftMouseDown, point, flags: flag)
            let up = try mouse(.leftMouseUp, point, flags: flag)
            #expect(tap.handler(down) === down)
            #expect(tap.handler(up) === up)
            #expect(try tap.handler(mouse(.leftMouseDown, point)) == nil)
            #expect(tap.handler(up) == nil)
        }
        #expect(try tap.handler(mouse(.leftMouseDown, point)) == nil)
        #expect(try tap.handler(mouse(.leftMouseDragged, .zero)) == nil)
        #expect(try tap.handler(mouse(.leftMouseDragged, point)) == nil)
        #expect(try tap.handler(mouse(.leftMouseUp, point)) == nil)
        #expect(try tap.handler(mouse(.leftMouseDown, point)) == nil)
        rig.trust.value = false
        #expect(try tap.handler(mouse(.leftMouseUp, point)) == nil)
        await rig.manager.notificationCenterActivation.waitUntilIdle()
        #expect(controller.clockBridgeBegins == 0 && controller.clockBridgeEnds == 0)
        #expect(!app.itemManager.isNotificationCenterLayoutSuspended)
        #expect(!rig.manager.notificationCenterInput.hasClockPress && rig.postedEventBatches.isEmpty)
    }

    @Test("A completed click can lift once and revocation cancels the queued replay")
    func completedClockClickRevokedBeforePosting() async throws {
        let (rig, app, controller, point) = makeClockRig(trusted: true)
        defer { rig.manager.stopAll() }
        let tap = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        #expect(try tap.handler(mouse(.leftMouseDown, point, flags: .maskAlphaShift)) == nil)
        #expect(controller.clockBridgeBegins == 0 && !app.itemManager.isNotificationCenterLayoutSuspended)
        #expect(try tap.handler(mouse(.leftMouseUp, point, flags: .maskAlphaShift)) == nil)
        #expect(controller.clockBridgeBegins == 1 && app.itemManager.isNotificationCenterLayoutSuspended)
        rig.trust.value = false
        rig.manager.standDownActiveTaps(cause: "after click")
        #expect(controller.clockBridgeEnds == 1)
        await rig.manager.notificationCenterActivation.waitUntilIdle()
        #expect(rig.postedEventBatches.isEmpty)
    }

    @Test("Turning the bridge off retires a pending press and the preference resets locally")
    func clockPreference() async throws {
        let (rig, app, controller, point) = makeClockRig(trusted: true)
        defer { rig.manager.stopAll() }
        let tap = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        #expect(try tap.handler(mouse(.leftMouseDown, point)) == nil)
        Defaults.set(true, forKey: .disableNotificationCenterBridge)
        rig.manager.notificationCenterPreferenceChanged()
        #expect(try tap.handler(mouse(.leftMouseUp, point)) == nil)
        let next = try mouse(.leftMouseDown, point)
        #expect(tap.handler(next) === next)
        await rig.manager.notificationCenterActivation.waitUntilIdle()
        #expect(rig.postedEventBatches.isEmpty && controller.clockBridgeBegins == 0)
        #expect(!app.itemManager.isNotificationCenterLayoutSuspended)
        #expect(!NotificationCenterActivation.isBridgeEnabled())
        AppSettings().resetPrivacy()
        #expect(NotificationCenterActivation.isBridgeEnabled())
    }

    @Test("Revoked Clock press stays balance-only across regain and never replays or acquires a new lease (Sol 1, Sol SF3)")
    func revokedClockPressStaysBalanceOnlyAcrossRegain() async throws {
        let (rig, appState, controller, clockPoint) = makeClockRig(trusted: true)
        let deadlineSleep = ManualSleepGate()
        defer { deadlineSleep.resume() }
        rig.taps.owedClockSleep = { _ in try await deadlineSleep.wait() }

        let clockTap = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        let down = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: clockPoint, mouseButton: .left))
        down.flags = []
        #expect(clockTap.handler(down) == nil)
        #expect(controller.clockBridgeBegins == 0 && !appState.itemManager.isNotificationCenterLayoutSuspended)

        // Stand-down marks the press balance-only. A held press cannot acquire a lease.
        rig.trust.value = false
        rig.manager.standDownActiveTaps(cause: "revoke during hold")
        #expect(controller.clockBridgeEnds == 0)
        #expect(!appState.itemManager.notificationCenterLayoutHold.isSettling)
        #expect(rig.manager.notificationCenterInput.hasBalanceOnlyClockPress)

        // Regain and rebuild BEFORE mouse-up: up over Clock swallows balance-only with ZERO replay and ZERO new lease.
        rig.trust.value = true
        rig.manager.rebuildActiveTaps(cause: "regain while button still held")
        let rebuiltTap = try #require(rig.taps.existing(.clockActivation) as? RecordingActiveTap)
        let up = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: clockPoint, mouseButton: .left))
        #expect(rebuiltTap.handler(up) == nil && rig.postedEventBatches.isEmpty)
        #expect(rig.taps.owedClockPressToken == nil, "the rebuilt tap must retire the deadline on release")
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(rig.postedEventBatches.isEmpty && controller.clockBridgeBegins == 0 && !rig.manager.notificationCenterInput.hasClockPress)
    }

    @Test("Original deadline retires the balance-only Clock press even across another trust loss", arguments: [false, true])
    func originalDeadlineRetiresRegainedBalanceOnlyPress(loseTrustAgain: Bool) async throws {
        let (rig, appState, _, clockPoint) = makeClockRig(trusted: true)
        defer { withExtendedLifetime(appState) {} }
        let deadlineSleep = ManualSleepGate()
        defer { deadlineSleep.resume() }
        rig.taps.owedClockSleep = { _ in try await deadlineSleep.wait() }

        let clockTap = try #require(rig.taps.tap(.clockActivation) as? RecordingActiveTap)
        let down = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: clockPoint, mouseButton: .left))
        down.flags = []
        #expect(clockTap.handler(down) == nil)

        rig.trust.value = false
        rig.manager.standDownActiveTaps(cause: "revoke before missing up")
        let originalToken = try #require(rig.taps.owedClockPressToken)
        let originalDeadline = try #require(rig.taps.clockTapOwedUntil)
        for _ in 0 ..< 20 where !deadlineSleep.isWaiting { await Task.yield() }
        rig.trust.value = true
        rig.manager.rebuildActiveTaps(cause: "regain before original deadline")
        let rebuiltTap = try #require(rig.taps.existing(.clockActivation) as? RecordingActiveTap)
        #expect(rig.manager.notificationCenterInput.hasBalanceOnlyClockPress)
        if loseTrustAgain {
            rig.trust.value = false
            rig.manager.standDownActiveTaps(cause: "revoke again before original deadline")
            #expect(rig.taps.owedClockPressToken == originalToken)
            #expect(rig.taps.clockTapOwedUntil == originalDeadline)
        }

        deadlineSleep.resume()
        for _ in 0 ..< 100 where rig.manager.notificationCenterInput.hasClockPress {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!rig.manager.notificationCenterInput.hasClockPress, "original deadline retires regained balance-only press")
        #expect(rebuiltTap.invalidated == loseTrustAgain)
    }

    @Test("Independent of stand-down or cancellation, flipping live trust before final send posts zero events and restores concealment immediately")
    func independentFinalSendTrustCheckRestoresImmediately() async throws {
        let rig = TapRig(trusted: true)
        let appState = AppState()
        let controller = RecordingSectionController()
        controller.bridgesClockActivation = true
        appState.menuBarManager.sectionController = controller
        rig.manager.appState = appState

        var pauseCount = 0
        rig.manager.notificationCenterActivation = NotificationCenterActivation(
            activate: { _ in },
            panelPresenting: { false }
        )

        // Flip trust to false inside the release-age pause WITHOUT calling standDownActiveTaps or cancel().
        await rig.manager.performNotificationCenterActivation(
            .clock(CGPoint(x: 1450, y: 12)),
            pause: { _ in
                pauseCount += 1
                rig.trust.value = false
            }
        )

        #expect(!rig.taps.isStoodDown, "standDownActiveTaps was intentionally not called")
        #expect(controller.clockBridgeBegins == 1, "lease was acquired while still trusted")
        #expect(controller.clockBridgeEnds == 1, "refused final send must restore concealment immediately")
        #expect(rig.postedEventBatches.isEmpty, "final live trust check before send must block event posting")
        #expect(pauseCount == 1, "no post-send panel wait may run after final send refusal")
    }

    @Test("EventTap.enable checks live trust before enabling a filtering port")
    func eventTapEnableEnforcesLiveTrust() {
        var reads = 0
        var enables = 0
        let untrusted = { () -> Bool in reads += 1; return false }
        let trusted = { () -> Bool in reads += 1; return true }

        let activeMouseTap = EventTap(label: "test-active", types: [.leftMouseDown], location: .sessionEventTap, placement: .headInsertEventTap, option: .defaultTap, opensPort: false) { _, event in event }
        let keyListenTap = EventTap(label: "test-key", types: [.keyDown], location: .hidEventTap, placement: .headInsertEventTap, option: .listenOnly, opensPort: false) { _, event in event }
        let passiveMouseTap = EventTap(label: "test-passive", types: [.mouseMoved], location: .hidEventTap, placement: .tailAppendEventTap, option: .listenOnly, opensPort: false) { _, event in event }
        defer {
            activeMouseTap.invalidate()
            keyListenTap.invalidate()
            passiveMouseTap.invalidate()
        }

        // Each enable runs outside #expect: the macro evaluates a call's arguments up front, which would read trust
        // through the autoclosure even where enable never asks.
        let activeRefused = !activeMouseTap.enable(trusted: untrusted(), performEnable: { enables += 1 })
        let keyRefused = !keyListenTap.enable(trusted: untrusted(), performEnable: { enables += 1 })
        #expect(activeRefused, "active tap enable refuses while untrusted")
        #expect(keyRefused, "key tap enable refuses while untrusted")
        #expect(enables == 0 && reads == 2)

        let passiveEnabled = passiveMouseTap.enable(trusted: untrusted(), performEnable: { enables += 1 })
        #expect(passiveEnabled, "passive mouse tap enables without trust")
        #expect(enables == 1 && reads == 2, "passive mouse monitor must perform zero trust reads on enable")

        let activeEnabled = activeMouseTap.enable(trusted: trusted(), performEnable: { enables += 1 })
        #expect(activeEnabled, "active tap enables when trusted")
        #expect(enables == 2 && reads == 3)
    }

    @Test("Cached tap lookup and the Notification Center hotkey enforce live trust")
    func tapCacheAndHotkeyEnforceLiveTrust() throws {
        let rig = TapRig(trusted: true)
        let existing = try #require(rig.taps.tap(.clockActivation))
        #expect(rig.taps.tap(.clockActivation) === existing)

        // Flip trust without calling standDownActiveTaps: cached tap must still be refused.
        rig.trust.value = false
        #expect(rig.taps.tap(.clockActivation) == nil, "HIDActiveTaps.tap must refuse cached taps when untrusted")

        // Hotkey handler bridges while trusted, refuses when untrusted, and skips trust reads on non-matching keys (Opus N4).
        let appState = AppState()
        let controller = RecordingSectionController()
        controller.bridgesClockActivation = true
        appState.menuBarManager.sectionController = controller
        rig.manager.appState = appState
        rig.manager.startAll()
        rig.manager.notificationCenterHotkeys = [SystemNotificationCenterHotkey(keyCode: 45, flags: .maskCommand)]
        let keyDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: true))
        keyDown.flags = .maskCommand
        let otherKey = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true))
        rig.trust.value = true
        let trustReadsBeforeOther = rig.trust.reads
        #expect(rig.manager.handleNotificationCenterHotkey(otherKey) === otherKey)
        #expect(rig.trust.reads == trustReadsBeforeOther, "non-matching key must perform zero trust reads (Opus N4)")
        #expect(rig.manager.handleNotificationCenterHotkey(keyDown) == nil, "trusted hotkey is bridged and consumed")
        let keyUp = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: false))
        keyUp.flags = .maskCommand
        _ = rig.manager.handleNotificationCenterHotkey(keyUp)

        rig.trust.value = false
        #expect(rig.manager.handleNotificationCenterHotkey(keyDown) === keyDown, "untrusted hotkey must pass through without bridging")
    }
}

// MARK: - Test Fakes

@MainActor
private final class TrustFlag {
    var value: Bool
    var reads = 0
    init(_ value: Bool) { self.value = value }
    func read() -> Bool { reads += 1; return value }
}

@MainActor
private final class ManualSleepGate {
    private var continuation: CheckedContinuation<Void, any Error>?
    private var uncancellable: CheckedContinuation<Void, Never>?
    private var isResumed = false
    var isWaiting: Bool { continuation != nil || uncancellable != nil }

    func wait() async throws {
        guard !isResumed else { return }
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func waitUncancellable() async {
        guard !isResumed else { return }
        await withCheckedContinuation { uncancellable = $0 }
    }

    func resume() {
        isResumed = true
        let cont = continuation
        continuation = nil
        cont?.resume()
        let uncancel = uncancellable
        uncancellable = nil
        uncancel?.resume()
    }
}

@MainActor
private final class TapRig {
    let trust: TrustFlag
    let factory = RecordingActiveTapFactory()
    let taps: HIDActiveTaps
    let manager: HIDEventManager
    var postedEventBatches: [[CGEvent]] = []

    init(trusted: Bool) {
        let trust = TrustFlag(trusted)
        self.trust = trust
        taps = HIDActiveTaps(isTrusted: { trust.read() }, factory: factory.make)
        manager = HIDEventManager(
            configuration: AppSettings(),
            factory: { _, _ in NullEventMonitor() },
            activeTaps: taps
        )
        taps.postNotificationCenterEvents = { [weak self] events in
            self?.postedEventBatches.append(events)
        }
    }
}

@MainActor
private final class RecordingActiveTapFactory {
    private(set) var made: [RecordingActiveTap] = []

    func make(_: HIDActiveTaps.Kind, handler: @escaping HIDActiveTaps.Handler) -> any ActiveTap {
        let tap = RecordingActiveTap(handler: handler)
        made.append(tap)
        return tap
    }
}

@MainActor
private final class RecordingActiveTap: ActiveTap {
    let handler: HIDActiveTaps.Handler
    private(set) var isEnabled = false
    private(set) var invalidated = false

    init(handler: @escaping HIDActiveTaps.Handler) { self.handler = handler }
    func ensureValid() -> Bool { !invalidated }
    func start() { isEnabled = !invalidated }
    func stop() { isEnabled = false }
    func invalidate() { invalidated = true; isEnabled = false }
}

@MainActor
final class NullEventMonitor: EventMonitorProtocol {
    var isRunning: Bool { false }
    func start() {}
    func stop() {}
    func ensureRunning() -> Bool { false }
}
