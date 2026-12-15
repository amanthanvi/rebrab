//
//  HIDActiveTaps.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// A tap that filters input, as HIDActiveTaps holds it, so tests can stand in a fake.
@MainActor
protocol ActiveTap: AnyObject {
    var isEnabled: Bool { get }
    /// Whether the tap's port is live, recreating it if macOS invalidated it.
    @discardableResult
    func ensureValid() -> Bool
    func start()
    func stop()
    /// Takes the tap out of the event stream for good.
    func invalidate()
}

extension EventTap: ActiveTap {}

/// The taps HIDEventManager filters input with: the show-on-click guard, the Clock bridge and the Notification Center
/// shortcut. Each is made on first use, and only while this process is trusted for Accessibility (EventTap+Trust):
/// without it no tap() is made, and the manager tears the ones it has down (HIDEventManager+ActiveTaps).
@MainActor
final class HIDActiveTaps {
    enum Kind: CaseIterable, Sendable {
        case showOnClickGuard
        case clockActivation
        case notificationCenterHotkey

        var label: String {
            switch self {
            case .showOnClickGuard: "showOnClickGuardTap"
            case .clockActivation: "clockActivationTap"
            case .notificationCenterHotkey: "notificationCenterHotkeyTap"
            }
        }
    }

    /// What a tap does with an event: the event to pass on, or nil to swallow it.
    typealias Handler = (CGEvent) -> CGEvent?
    /// Makes a tap of a kind around its handler.
    typealias Factory = @MainActor (Kind, @escaping Handler) -> any ActiveTap

    /// Accessibility, read live (preflight only, never a prompt).
    let isTrusted: () -> Bool
    private let factory: Factory
    private var handlers: [Kind: Handler] = [:]
    private var taps: [Kind: any ActiveTap] = [:]

    /// Whether the taps were stood down for want of Accessibility and wait to be made fresh once it's back.
    var isStoodDown = false

    /// When the Clock tap, kept after a stand-down for a mouse-up it owes, has to go whatever it still owes.
    var clockTapOwedUntil: ContinuousClock.Instant?
    /// Identity of the specific owed Clock press and tap instance, so a stale timer can never affect a rebuilt tap.
    var owedClockPressToken: UUID?
    var owedClockDeadlineTask: Task<Void, Never>?
    /// How the owed-press deadline sleeps; tests replace this to drive timeout deterministically.
    var owedClockSleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Posts replayed Notification Center CGEvents; tests replace this to assert zero sends without touching live HID.
    var postNotificationCenterEvents: @MainActor ([CGEvent]) -> Void = { events in
        for event in events {
            event.post(tap: .cghidEventTap)
        }
    }

    init(isTrusted: @escaping () -> Bool = { EventTap.isProcessTrusted() }, factory: @escaping Factory = HIDActiveTaps.liveTap) {
        self.isTrusted = isTrusted
        self.factory = factory
    }

    func setHandler(_ handler: @escaping Handler, for kind: Kind) {
        handlers[kind] = handler
    }

    /// The tap of this kind if one has been made. Never makes one, so stopping a tap never creates it.
    func existing(_ kind: Kind) -> (any ActiveTap)? {
        taps[kind]
    }

    /// The tap of this kind, made now if it wasn't; nil when stood down or without Accessibility.
    func tap(_ kind: Kind) -> (any ActiveTap)? {
        guard !isStoodDown, isTrusted() else { return nil }
        if let tap = taps[kind] { return tap }
        guard let handler = handlers[kind] else { return nil }
        let tap = factory(kind, handler)
        taps[kind] = tap
        return tap
    }

    func cancelOwedClockDeadline() {
        owedClockDeadlineTask?.cancel()
        owedClockDeadlineTask = nil
        owedClockPressToken = nil
        clockTapOwedUntil = nil
    }

    isolated deinit {
        owedClockDeadlineTask?.cancel()
    }

    /// Takes these taps out of the event stream and forgets them; a later tap(_:) makes a fresh one.
    func tearDown(_ kinds: some Sequence<Kind>) {
        for kind in kinds {
            taps.removeValue(forKey: kind)?.invalidate()
        }
    }

    /// The app's taps: active, each at the head of its stage of the stream.
    static func liveTap(_ kind: Kind, handler: @escaping Handler) -> any ActiveTap {
        let (types, location): ([CGEventType], EventTap.Location) = switch kind {
        case .showOnClickGuard: ([.leftMouseDown, .leftMouseUp], .sessionEventTap)
        case .clockActivation: ([.leftMouseDown, .leftMouseUp, .leftMouseDragged], .sessionEventTap)
        case .notificationCenterHotkey: ([.keyDown, .keyUp], .hidEventTap)
        }
        return EventTap(label: kind.label, types: types, location: location, placement: .headInsertEventTap, option: .defaultTap) { _, event in
            handler(event)
        }
    }
}
