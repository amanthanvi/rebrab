//
//  ScreenRecordingPermission+Copy.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension ScreenRecordingPermission {
    /// macOS asks again from time to time whether to keep the grant, and no public route draws other
    /// apps' items without it.
    static let reminder = String(localized: "macOS may ask again from time to time whether to keep allowing it.")

    /// What the grant adds, then the reminder, for the Privacy pane.
    static let details = [
        String(localized: "Show live previews of your menu bar items."),
        String(localized: "Sample colors from the menu bar to adjust its tint and appearance."),
        String(localized: "Find menu bar items visually when searching."),
        reminder,
    ]

    /// The onboarding row's line, which says it too.
    static let summary = String(localized: "Show live previews of your menu bar items.") + " " + reminder
}
