//
//  AccessibilityTrustSignal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// How the app and its in-process modules hear that Accessibility went away while they run (ONB-016).
public enum AccessibilityTrustSignal {
    /// Posted by the app on the default center, on the main queue, when it finds this process no longer trusted for
    /// Accessibility, such as when the window server disables an active tap after the grant was turned off. A module
    /// holding an active tap re-reads its permissions and stands the tap down.
    public static let lost = Notification.Name("com.amanthanvi.rebrab.accessibilityTrustLost")

    /// The distributed notification macOS posts when the Accessibility list changes. Undocumented, so it only ever
    /// prompts a read, after `settle` (the trust value lags it), and a timed check stays the backstop.
    public static let systemListChanged = Notification.Name("com.apple.accessibility.api")

    /// How long after `systemListChanged` the trust value is read.
    public static let settle: Duration = .milliseconds(500)
}
