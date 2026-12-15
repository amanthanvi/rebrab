//
//  ActiveTapTrustTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCore
import Testing
@testable import Thaw

/// No tap that filters input runs without Accessibility (ONB-016). None is made or turned back on while untrusted; the
/// ones made go when it's gone, the Clock tap after the mouse-up it owes; they're made fresh once it's back. Fake trust
/// reads and fake taps: no test makes a real tap or reads TCC.
@MainActor
@Suite("Active taps without Accessibility", .serialized, .scratchDefaults)
struct ActiveTapTrustTests {
    // MARK: EventTap's rules

    @Test("A tap filters input when it can hold an event back or sees keys")
    func filtersInput() {
        let mouse = CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
        let keys = CGEventMask(1 << CGEventType.keyDown.rawValue)
        #expect(EventTap.filtersInput(option: .defaultTap, mask: mouse))
        #expect(EventTap.filtersInput(option: .listenOnly, mask: keys))
        #expect(!EventTap.filtersInput(option: .listenOnly, mask: mouse))
    }

    @Test("Without Accessibility no filtering tap is made; a listen-only mouse tap is, without a trust read")
    func creation() {
        let mouse = CGEventMask(1 << CGEventType.mouseMoved.rawValue)
        let keys = CGEventMask(1 << CGEventType.keyUp.rawValue)
        var reads = 0
        let untrusted = { () -> Bool in reads += 1; return false }
        // Outside #expect, which evaluates an autoclosure argument eagerly to show it.
        let mouseTap = EventTap.admitsCreation(option: .defaultTap, mask: mouse, trusted: untrusted())
        let keyListener = EventTap.admitsCreation(option: .listenOnly, mask: keys, trusted: untrusted())
        #expect(!mouseTap && !keyListener)
        #expect(reads == 2)
        let mouseListener = EventTap.admitsCreation(option: .listenOnly, mask: mouse, trusted: untrusted())
        #expect(mouseListener)
        #expect(reads == 2, "a tap that doesn't filter needs no trust read")
        #expect(EventTap.admitsCreation(option: .defaultTap, mask: keys, trusted: true))
    }

    @Test("A disabled tap turns itself back on only when it listens, or while trusted")
    func disableResponse() {
        #expect(EventTap.responseToDisable(option: .defaultTap, trusted: false) == .standDown)
        #expect(EventTap.responseToDisable(option: .defaultTap, trusted: true) == .reenable)
        #expect(EventTap.responseToDisable(option: .listenOnly, trusted: false) == .reenable)
    }

    // MARK: The holder

    @Test("Without Accessibility the holder makes no tap; with it, one per kind, and a fresh one after a teardown")
    func holder() {
        let rig = Rig(trusted: false)
        #expect(rig.taps.tap(.clockActivation) == nil)
        #expect(rig.factory.made.isEmpty)
        rig.trust.value = true
        let first = rig.taps.tap(.clockActivation)
        #expect(rig.taps.tap(.clockActivation) === first)
        #expect(rig.factory.made.count == 1)
        rig.taps.tearDown([.clockActivation])
        #expect((first as? FakeTap)?.invalidated == true)
        #expect(rig.taps.existing(.clockActivation) == nil)
        let second = rig.taps.tap(.clockActivation)
        #expect(second !== first)
        #expect(rig.factory.made.count == 2)
    }

    // MARK: The manager

    @Test("Losing Accessibility stands every filtering tap down; the synchronizers and health check then make none")
    func standDown() {
        let rig = Rig(trusted: true)
        let made = HIDActiveTaps.Kind.allCases.compactMap { rig.taps.tap($0) as? FakeTap }
        made.forEach { $0.start() }
        #expect(made.count == 3)
        rig.trust.value = false
        rig.manager.checkAccessibilityForTaps(cause: "test")
        #expect(rig.taps.isStoodDown)
        let allInvalidated = made.allSatisfy(\.invalidated)
        #expect(allInvalidated)
        let noneLeft = HIDActiveTaps.Kind.allCases.allSatisfy { rig.taps.existing($0) == nil }
        #expect(noneLeft)
        rig.manager.synchronizeClockActivationTap()
        rig.manager.synchronizeNotificationCenterHotkeyTap()
        rig.manager.performHealthCheck()
        #expect(rig.factory.made.count == 3, "nothing made while untrusted")
    }

    @Test("A Clock press still held without Accessibility makes no tap")
    func heldPressMakesNoTap() {
        let rig = Rig(trusted: false)
        rig.manager.notificationCenterInput.beginClockPress(at: .zero, bounds: CGRect(x: -5, y: -5, width: 10, height: 10))
        rig.manager.synchronizeClockActivationTap()
        #expect(rig.factory.made.isEmpty)
    }

    @Test("The Clock tap stays for the mouse-up it owes, then goes once that has come")
    func owedMouseUp() async throws {
        let rig = Rig(trusted: true)
        let clock = try #require(rig.taps.tap(.clockActivation) as? FakeTap)
        let others = [rig.taps.tap(.showOnClickGuard), rig.taps.tap(.notificationCenterHotkey)].compactMap { $0 as? FakeTap }
        rig.manager.notificationCenterInput.beginClockPress(at: .zero, bounds: CGRect(x: -5, y: -5, width: 10, height: 10))
        rig.trust.value = false
        rig.manager.checkAccessibilityForTaps(cause: "test")
        let othersInvalidated = others.allSatisfy(\.invalidated)
        #expect(othersInvalidated)
        #expect(!clock.invalidated, "kept for the mouse-up")
        #expect(rig.taps.existing(.clockActivation) === clock)

        let up = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: .zero, mouseButton: .left))
        #expect(clock.handler(up) == nil, "the owed mouse-up is swallowed with its press")
        for _ in 0 ..< 100 where !clock.invalidated {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(clock.invalidated)
        #expect(rig.taps.existing(.clockActivation) == nil)
    }

    @Test("A Clock tap whose mouse-up never comes goes after its limit, and the press is dropped")
    func owedMouseUpLimit() throws {
        let rig = Rig(trusted: true)
        let clock = try #require(rig.taps.tap(.clockActivation) as? FakeTap)
        rig.manager.notificationCenterInput.beginClockPress(at: .zero, bounds: CGRect(x: -5, y: -5, width: 10, height: 10))
        rig.trust.value = false
        rig.manager.checkAccessibilityForTaps(cause: "test")
        rig.manager.checkAccessibilityForTaps(cause: "test")
        #expect(!clock.invalidated)
        rig.clock.now = rig.clock.now.advanced(by: HIDEventManager.clockTapOwedLimit)
        rig.manager.checkAccessibilityForTaps(cause: "test")
        #expect(clock.invalidated)
        #expect(!rig.manager.notificationCenterInput.hasClockPress)
    }

    @Test("Accessibility back: the taps are made fresh, never the stood-down ones revived, the kept Clock tap included")
    func rebuild() throws {
        let rig = Rig(trusted: true)
        let old = try #require(rig.taps.tap(.showOnClickGuard) as? FakeTap)
        let keptClock = try #require(rig.taps.tap(.clockActivation) as? FakeTap)
        rig.manager.notificationCenterInput.beginClockPress(at: .zero, bounds: CGRect(x: -5, y: -5, width: 10, height: 10))
        rig.trust.value = false
        rig.manager.checkAccessibilityForTaps(cause: "test")
        #expect(!keptClock.invalidated, "kept for its mouse-up")
        rig.trust.value = true
        rig.manager.checkAccessibilityForTaps(cause: "test")
        #expect(!rig.taps.isStoodDown)
        #expect(keptClock.invalidated, "the kept tap isn't revived")
        let new = try #require(rig.taps.tap(.showOnClickGuard) as? FakeTap)
        #expect(new !== old)
        #expect(old.invalidated && !new.invalidated)
        let clock = try #require(rig.taps.tap(.clockActivation) as? FakeTap)
        #expect(clock !== keptClock)
    }

    @Test("The app's word that Accessibility is gone stands the taps down")
    func trustLostSignal() async throws {
        let rig = Rig(trusted: true)
        let tap = try #require(rig.taps.tap(.notificationCenterHotkey) as? FakeTap)
        rig.manager.observeAccessibilityTrust()
        rig.trust.value = false
        NotificationCenter.default.post(name: AccessibilityTrustSignal.lost, object: nil)
        for _ in 0 ..< 100 where !tap.invalidated {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(tap.invalidated)
        #expect(rig.taps.isStoodDown)
    }
}

// MARK: - Fakes

@MainActor
private final class Flag {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

@MainActor
private final class ManualClock {
    var now = ContinuousClock.now
}

/// A manager with fake monitors, a fake trust read and fake taps.
@MainActor
private struct Rig {
    let trust: Flag
    let factory: FakeTapFactory
    let clock: ManualClock
    let taps: HIDActiveTaps
    let manager: HIDEventManager

    init(trusted: Bool) {
        let trust = Flag(trusted), factory = FakeTapFactory(), clock = ManualClock()
        self.trust = trust
        self.factory = factory
        self.clock = clock
        taps = HIDActiveTaps(isTrusted: { trust.value }, factory: factory.make)
        manager = HIDEventManager(
            configuration: AppSettings(),
            factory: { _, _ in NoMonitor() },
            activeTaps: taps,
            now: { clock.now }
        )
    }
}

@MainActor
private final class FakeTapFactory {
    private(set) var made: [FakeTap] = []

    func make(_: HIDActiveTaps.Kind, handler: @escaping HIDActiveTaps.Handler) -> any ActiveTap {
        let tap = FakeTap(handler: handler)
        made.append(tap)
        return tap
    }
}

@MainActor
private final class FakeTap: ActiveTap {
    let handler: HIDActiveTaps.Handler
    private(set) var isEnabled = false
    private(set) var invalidated = false

    init(handler: @escaping HIDActiveTaps.Handler) {
        self.handler = handler
    }

    func ensureValid() -> Bool {
        !invalidated
    }

    func start() {
        isEnabled = !invalidated
    }

    func stop() {
        isEnabled = false
    }

    func invalidate() {
        invalidated = true
        isEnabled = false
    }
}

@MainActor
private final class NoMonitor: EventMonitorProtocol {
    var isRunning: Bool {
        false
    }

    func start() {}
    func stop() {}
    func ensureRunning() -> Bool {
        false
    }
}
