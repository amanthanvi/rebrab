//
//  SearchIndex+Privacy.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

nonisolated extension SearchIndex {
    // MARK: Privacy Rows

    /// Rows in the Privacy pane. None have a settings property, so the drift
    /// guard does not cover them.
    static let privacyEntries: [SearchEntry] = [
        SearchEntry(
            id: "privacy.accessibility",
            title: "Accessibility",
            descriptionText: String(localized: "Lets \(Constants.displayName) read and move menu bar items. Required."),
            pane: .privacy,
            section: "Permissions",
            keywords: ["accessibility", "permission", "grant", "access", "privacy", "required"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.screenRecording",
            title: "Screen Recording",
            descriptionText: String(localized: "Lets Rebrab capture menu bar item images for search, the layout editor and the Rebrab Bar. Optional."),
            pane: .privacy,
            section: "Permissions",
            keywords: ["screen recording", "permission", "grant", "capture", "privacy", "optional", "images"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.revealLockHidden",
            title: "Ask to show Hidden",
            descriptionText: String(localized: "Asks for Touch ID or your password before the Hidden section shows. A privacy screen, not a security boundary."),
            pane: .privacy,
            section: "Reveal lock",
            keywords: ["touch id", "password", "lock", "hidden", "reveal", "privacy", "authenticate"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.revealLockAlwaysHidden",
            title: "Ask to show Always Hidden",
            descriptionText: String(localized: "Asks for Touch ID or your password before the Always Hidden section shows. A privacy screen, not a security boundary."),
            pane: .privacy,
            section: "Reveal lock",
            keywords: ["touch id", "password", "lock", "always hidden", "reveal", "privacy", "authenticate"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.notificationCenterBridge",
            title: "Allow Notification Center while hiding items",
            descriptionText: String(localized: "In Standard, the clock and Notification Center shortcut can temporarily show locked items."),
            pane: .privacy,
            section: "Reveal lock",
            keywords: ["notification center", "clock", "fn n", "privacy", "hidden", "lock", "flash"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.notifications",
            title: "Notifications",
            descriptionText: String(localized: "Get macOS notifications for shortcut changes and any weather alerts you enable."),
            pane: .privacy,
            section: "Permissions",
            keywords: ["notifications", "alerts", "permission", "banner", "shortcut", "optional"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.notchPermissions",
            // The row is the section itself, like "What Rebrab sees" below.
            title: "Notch suite",
            descriptionText: String(localized: "The permissions notch modules may ask for, such as Automation, Location, Calendars and Bluetooth. Each is asked for only when you switch on a module that needs it."),
            pane: .privacy,
            keywords: [
                "notch", "permission", "automation", "apple events", "location", "calendars", "bluetooth",
                "airpods", "input monitoring", "paste from other apps", "clipboard", "screen recording", "privacy",
            ],
            property: nil
        ),
        SearchEntry(
            id: "privacy.captureInspector",
            // The row is the section itself: "What Rebrab sees" is the pane's
            // section header, so no separate section is attached.
            title: "What Rebrab sees",
            descriptionText: String(localized: "Crop regions are the exact pixels \(Constants.displayName) reads for each menu bar item. Frames are shown once and never saved to disk."),
            pane: .privacy,
            keywords: ["capture", "crop", "inspector", "privacy", "screen", "screen recording", "band", "pixels", "sees"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.updateChecks",
            title: "Check for updates automatically",
            descriptionText: String(localized: "Allow Rebrab to check GitHub for updates in the background. Downloads start only when you ask."),
            pane: .privacy,
            section: "Network access",
            keywords: ["updates", "automatic", "release", "network", "download", "github", "battery", "power"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.widgetsNetworkAccess",
            title: "Let widgets make web requests",
            descriptionText: String(localized: "Web page requests the HTTPS address you enter. Weather sends your chosen coordinates, rounded to two decimal places, to Open-Meteo. Turn this off to stop both sources."),
            pane: .privacy,
            section: "Network access",
            keywords: ["network", "widgets", "web", "web page", "weather", "open-meteo", "url", "request", "https", "privacy", "internet", "online"],
            property: .widgets("widgetsNetworkAccess")
        ),
    ]
}
