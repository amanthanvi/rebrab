//
//  Defaults+EventDelivery.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// How Rebrab moves items and talks to other apps.
nonisolated extension Defaults.DefaultValue {
    static let menuBarOrderFulfillmentTimeout: TimeInterval = 3
    /// Route screen capture through the MenuBarCaptureService helper, so a
    /// leaking or wedged capture is retired with the helper, not the app.
    /// On unless a user turned it off.
    static let captureViaXPCService = true
    /// Route the ambient menu bar walk and the pointer-path reads and
    /// presses through the bundled AX helper, so a hung app blocks the
    /// helper instead of Thaw. On unless a user turned it off.
    static let axEnumerationViaSubprocess = true
    static let axMessagingTimeout = 1.0
    /// On by default: plan section-order drags with the LCS planner, one
    /// move per misplaced item, instead of the pairwise walk.
    static let useLCSSectionOrderPlanner = true
    /// On by default: Settings runs in a process of its own, so its memory goes away when the window closes.
    static let settingsInOwnProcess = true
    /// Input-idle window (ms) before a synthetic move warps the cursor, so
    /// it never lands between the user's own movements. Default: 50.
    static let inputPauseThresholdMs = 50
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's event delivery settings.
    static var eventDeliveryRegistrations: [Key: Any] {
        [
            .menuBarOrderFulfillmentTimeout: DefaultValue.menuBarOrderFulfillmentTimeout,
            .captureViaXPCService: DefaultValue.captureViaXPCService,
            .axEnumerationViaSubprocess: DefaultValue.axEnumerationViaSubprocess,
            .axMessagingTimeout: DefaultValue.axMessagingTimeout,
            .useLCSSectionOrderPlanner: DefaultValue.useLCSSectionOrderPlanner,
            .inputPauseThresholdMs: DefaultValue.inputPauseThresholdMs,
            .settingsInOwnProcess: DefaultValue.settingsInOwnProcess,
        ]
    }
}
