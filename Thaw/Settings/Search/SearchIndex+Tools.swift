//
//  SearchIndex+Tools.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

nonisolated extension SearchIndex {
    // MARK: Tools

    /// Rows in the Troubleshooting pane, in the pane's own order. Mostly one-shot
    /// maintenance actions with no persisted settings property; the diagnostic
    /// logging toggle is the exception and keeps its property link so the
    /// drift guard covers it.
    /// Entries for rows the pane hides, such as Rebuild Saved Layout while
    /// layout writes are unavailable, are left out.
    static let toolsEntries: [SearchEntry] = [
        SearchEntry(
            id: "advanced.enableDiagnosticLogging",
            title: "Enable diagnostic logging",
            descriptionText: String(localized: "Writes detailed debug logs to a file for troubleshooting. Log files are saved to ~/Library/Logs/Rebrab/."),
            pane: .tools,
            section: "Diagnostics",
            keywords: ["diagnostic", "logging", "debug", "logs", "troubleshoot", "tools"],
            property: .tools("enableDiagnosticLogging")
        ),
        SearchEntry(
            id: "tools.diagnosticLogMaxSizeMB",
            title: "Maximum file size",
            descriptionText: String(localized: "A new log file starts once the current one reaches this size."),
            pane: .tools,
            section: "Diagnostics",
            keywords: ["log", "size", "megabytes", "rotate", "rotation", "diagnostics"],
            property: .tools("diagnosticLogMaxSizeMB"),
            needsDiagnosticLogging: true
        ),
        SearchEntry(
            id: "tools.diagnosticLogRetentionDays",
            title: "Delete logs after",
            descriptionText: String(localized: "Older log files are deleted after this many days."),
            pane: .tools,
            section: "Diagnostics",
            keywords: ["log", "retention", "days", "keep", "delete", "diagnostics"],
            property: .tools("diagnosticLogRetentionDays"),
            needsDiagnosticLogging: true
        ),
        SearchEntry(
            id: "tools.diagnosticLogRotationInterval",
            title: "Start a new file",
            descriptionText: String(localized: "Start a new log file every hour or day, on top of the size limit."),
            pane: .tools,
            section: "Diagnostics",
            keywords: ["log", "rotate", "rotation", "hourly", "daily", "diagnostics"],
            property: .tools("diagnosticLogRotationInterval"),
            needsDiagnosticLogging: true
        ),
        SearchEntry(
            id: "tools.exportLogs",
            title: "Export logs",
            descriptionText: String(localized: "Zip the logs and any capture samples into one file to attach to a bug report."),
            pane: .tools,
            section: "Files for a bug report",
            keywords: ["export", "logs", "zip", "bug report", "attach", "capture samples", "diagnostics"],
            property: nil
        ),
        SearchEntry(
            id: "tools.saveItemList",
            title: "Save item list",
            descriptionText: String(localized: "Save a list of every menu bar item Rebrab can see."),
            pane: .tools,
            section: "Files for a bug report",
            keywords: ["item list", "dump", "items", "menu bar items", "bug report", "diagnostics"],
            property: nil
        ),
        SearchEntry(
            id: "tools.settingsBackups",
            title: "Settings backups",
            descriptionText: String(localized: "Back up preferences, restore previous settings or transfer settings and profiles between Macs."),
            pane: .tools,
            section: "Repair",
            keywords: ["restore", "backup", "previous", "undo", "settings", "reset", "export settings", "import settings", "transfer", "profiles"],
            property: nil
        ),
        SearchEntry(
            id: "tools.resetAllSettings",
            title: "Reset all settings",
            descriptionText: String(localized: "Restore every \(Constants.displayName) setting to its default value."),
            pane: .tools,
            section: "Reset",
            keywords: ["reset", "defaults", "settings", "tools"],
            property: nil
        ),
        SearchEntry(
            id: "tools.restoreMissingMenuBarItems",
            title: "Restore missing menu bar items",
            descriptionText: String(localized: "Restore app visibility without resetting saved positions or section assignments."),
            pane: .tools,
            section: "Repair",
            keywords: ["missing", "icons", "visibility", "recovery", "native", "hidden", "control center"],
            property: nil
        ),
        SearchEntry(
            id: "tools.restartMenuBar",
            title: "Restart the menu bar",
            descriptionText: String(localized: "Restarts the system's menu bar service when it gets stuck, for example on top of full-screen apps. Your layout is kept."),
            pane: .tools,
            section: "Repair",
            keywords: ["restart", "menu bar", "stuck", "full screen", "fullscreen", "killall", "MenuBarAgent", "tools"],
            property: nil
        ),
        SearchEntry(
            id: "tools.resetMenuBarLayoutPositions",
            title: "Rebuild your saved layout",
            descriptionText: String(localized: "Writes your saved layout to the menu bar again: items on it and items stuck off it go back to their places; overflowed and Apple items stay. Rebrab saves a backup first."),
            pane: .tools,
            section: "Repair",
            keywords: ["layout", "positions", "rebuild", "stuck", "missing", "bring back", "tools"],
            property: nil
        ),
        SearchEntry(
            id: "tools.layoutBackups",
            title: "Layout backups",
            descriptionText: String(localized: "Restore an earlier layout. Rebrab saves what the bar shows before it applies a profile, imports, resets, restores or rebuilds, and keeps the newest 10 of your changes and of its automatic ones."),
            pane: .tools,
            section: "Repair",
            keywords: ["backup", "restore", "undo", "layout", "profile", "tools"],
            property: nil
        ),
        SearchEntry(
            id: "tools.macOSChecklist",
            title: "Checklist for missing menu bar items",
            descriptionText: String(localized: "Checks the Applications folder, switches in System Settings › Menu Bar, and apps updated while they ran."),
            pane: .tools,
            section: "Repair",
            keywords: ["checklist", "missing", "applications folder", "system settings", "switch", "update", "tools", "f.lux", "iStat Menus", "zoom", "magnification"],
            property: nil
        ),
        SearchEntry(
            id: "tools.resetPermissions",
            title: "Reset permissions",
            descriptionText: String(localized: "Clear Accessibility and Screen Recording decisions for \(Constants.displayName)."),
            pane: .tools,
            section: "Repair",
            keywords: ["permissions", "accessibility", "screen recording", "tccutil", "tools"],
            property: nil
        ),
    ].compactMap { entry in
        guard ["tools.resetMenuBarLayoutPositions", "tools.layoutBackups"].contains(entry.id) else { return entry }
        guard MaintenanceTools.layoutWritesAreAvailable else { return nil }
        // Shown, as the pane shows these rows, only while the app can read the order table.
        var gated = entry
        gated.needsLayoutTable = true
        return gated
    }
}
