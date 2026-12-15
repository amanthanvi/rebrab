//
//  EventTap+Trust.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import Foundation
import NotchCore
import Synchronization

/// What a tap may do without Accessibility (ONB-016). A tap that filters input (an active tap, or any tap that sees key
/// events) sits in the path of every matching event. Once Accessibility is turned off, such a tap that stays installed,
/// or is turned back on after each timeout, is reported by other projects to stall input across the system (council
/// F1; not reproduced here). So none is made while this process isn't trusted, and one the window server disabled is
/// turned back on only while trusted; otherwise the owner is told (AccessibilityTrustSignal.lost) and tears it down.
/// Listen-only mouse taps can't hold an event back and are left alone.
nonisolated extension EventTap {
    /// Accessibility, read live: preflight only, never a prompt. Tests of the owners pass their own read instead.
    nonisolated(unsafe) static var isProcessTrusted: @Sendable () -> Bool = { AXIsProcessTrusted() }

    /// The key events a mask can carry.
    static let keyEventsMask: CGEventMask = [CGEventType.keyDown, .keyUp, .flagsChanged]
        .reduce(into: CGEventMask(0)) { $0 |= 1 << $1.rawValue }

    /// Whether a tap with this option and mask filters input: it can hold events back, or it sees keystrokes.
    static func filtersInput(option: CGEventTapOptions, mask: CGEventMask) -> Bool {
        option != .listenOnly || mask & keyEventsMask != 0
    }

    /// Whether a tap may be made or enabled: always one that doesn't filter input, and one that does only while trusted.
    /// The trust read runs only for a tap that filters.
    static func admitsCreation(option: CGEventTapOptions, mask: CGEventMask, trusted: @autoclosure () -> Bool) -> Bool {
        !filtersInput(option: option, mask: mask) || trusted()
    }

    /// Switches the tap on and attaches it to the run loop.
    @discardableResult
    func enable(
        trusted: @autoclosure () -> Bool = EventTap.isProcessTrusted(),
        performEnable: (() -> Void)? = nil
    ) -> Bool {
        guard Self.admitsCreation(option: creationOption, mask: creationMask, trusted: trusted()) else {
            Self.logUntrustedRefusalOnce(label)
            return false
        }
        if let performEnable {
            performEnable()
            return true
        }
        return activateMachPort()
    }

    /// What a tap the window server disabled does next.
    enum DisableResponse: Equatable {
        /// Turns itself back on.
        case reenable
        /// Stays off and tells its owner Accessibility is gone.
        case standDown
    }

    /// A listen-only tap turns itself back on, and any tap while trusted; an active one without Accessibility stands down.
    static func responseToDisable(option: CGEventTapOptions, trusted: @autoclosure () -> Bool) -> DisableResponse {
        option == .listenOnly || trusted() ? .reenable : .standDown
    }

    /// Tells the app and its modules, on the main queue, that Accessibility is gone.
    static func postTrustLost() {
        AccessibilityTrustGeneration.bump()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: AccessibilityTrustSignal.lost, object: nil)
        }
    }

    /// Whether an untrusted refusal has been logged since a filtering tap was last made.
    private static let loggedUntrustedRefusal = Mutex(false)

    /// Logs the first refusal to make a filtering tap without Accessibility, not every retry.
    static func logUntrustedRefusalOnce(_ label: String) {
        guard loggedUntrustedRefusal.withLock({ logged in defer { logged = true }; return !logged }) else { return }
        diagLog.warning("Event tap \"\(label)\" not made: it filters input and \(Constants.displayName) isn't trusted for Accessibility; no tap that filters input is made until it is")
    }

    /// A filtering tap was made, so the next untrusted refusal is logged again.
    static func noteTrustedCreation() {
        loggedUntrustedRefusal.withLock { $0 = false }
    }
}
