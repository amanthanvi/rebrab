//
//  AXItemPresser.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarModel

/// Opens an item's menu with an Accessibility press, never a synthetic event
/// (ADR 0014, Present). A press blocks the owner until its menu closes, so it
/// is sent with a short timeout and judged by whether the owner then shows a
/// menu or popover window. The fallback point is never clicked: Rebrab posts
/// no events into other apps.
nonisolated struct AXItemPresser: MenuBarItemPressing {
    /// How long a press waits for the owner before counting it as delivered.
    static let messagingTimeout: Float = 0.25

    #if DEBUG
    /// Test-only action sink so unit tests exercising `mayCommit` never invoke live AX IPC on the host.
    @TaskLocal static var performActionOverride: (@Sendable (AXUIElement, String) -> AXError)?
    #endif

    func press(
        _ target: MenuBarItemPressTarget,
        at _: CGPoint?,
        mayCommit: @Sendable () -> Bool
    ) async -> MenuBarItemPressOutcome {
        AXUIElementSetMessagingTimeout(target.element, Self.messagingTimeout)
        guard mayCommit() else {
            return MenuBarItemPressOutcome(
                didOpen: false,
                wasRefused: true,
                diagnosticDescription: "AXPress refused before submission"
            )
        }
        let result: AXError
        #if DEBUG
        if let override = Self.performActionOverride {
            result = override(target.element, kAXPressAction)
        } else {
            result = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
        }
        #else
        result = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
        #endif
        switch result {
        case .success, .cannotComplete:
            // Give the owner a moment to put its menu window up.
            for _ in 0 ..< 10 {
                if !MenuPresence.openWindows(ownerPID: target.ownerPID).isEmpty {
                    return MenuBarItemPressOutcome(didOpen: true, diagnosticDescription: "AXPress (\(result.rawValue)); menu window open")
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
            return MenuBarItemPressOutcome(didOpen: false, wasDelivered: true, diagnosticDescription: "AXPress (\(result.rawValue)); no menu window")
        default:
            return MenuBarItemPressOutcome(didOpen: false, diagnosticDescription: "AXPress failed (\(result.rawValue))")
        }
    }
}
