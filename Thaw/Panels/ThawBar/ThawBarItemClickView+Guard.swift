//
//  ThawBarItemClickView+Guard.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension ThawBarItemClickView.Represented {
    /// The event's position, even when the pointer has moved on by the time AppKit delivers it.
    func screenPoint(for event: NSEvent) -> CGPoint {
        event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }

    /// Only our own Bar buttons can opt in. No tap, replay or timer, and the keyboard and VoiceOver
    /// call the actions directly. Recheck on release so losing access or disabling the option lets go.
    func guardedTarget(for event: NSEvent) -> ThawBarItemPress.Target? {
        guard let appState, appState.settings.thawBar.guardMovingItemClicks,
              event.modifierFlags.isDisjoint(with: [.command, .option, .shift, .control, .function]),
              let window, event.window === window,
              !appState.hidEventManager.activeTaps.isStoodDown, LiveAccessibilityTrust.isTrusted()
        else { return nil }
        let frame = window.convertToScreen(convert(bounds, to: nil))
        guard !frame.isEmpty, !frame.isInfinite else { return nil }
        return .init(id: item.uniqueIdentifier, frame: frame, timestamp: event.timestamp, trust: AccessibilityTrustGeneration.current)
    }
}
