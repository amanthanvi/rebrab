//
//  LayoutBackups+Report.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension LayoutBackups {
    /// What a restore or a rebuild changed, as the writer and the record report it (LayoutApplyReport), and what a
    /// restore couldn't put back: the backup's items the bar doesn't list now (kept for when their apps come back),
    /// and its Visible items that were on the bar and aren't now.
    nonisolated struct Outcome: Codable, Equatable, Sendable {
        /// The order-table keys the writer changed.
        var keysWritten: Int
        /// The items that show in another section than before.
        var sectionsChanged: Int
        /// The apps whose pinned section changed.
        var pinnedChanged = 0
        var absent: Int
        var spacersKeptVisible: Int?
        var spacersChanged: Bool?
        var backupName: String?
        /// The names of the backup's Visible items, on the bar when it was saved, that MenuBarAgent's bar read puts in
        /// macOS's overflow now: there's no room for them.
        var inOverflow: [String] = []
        /// The names of those that aren't drawn on the bar now, for a reason the bar read doesn't show.
        var offBar: [String] = []

        var changedNothing: Bool {
            keysWritten == 0 && sectionsChanged == 0 && pinnedChanged == 0 && (spacersKeptVisible ?? 0) == 0 && spacersChanged != true
        }
    }

    /// What Tools says after a rebuild: exactly what was written, and the backup to undo it with.
    static func summary(of outcome: Outcome) -> String {
        var parts = [String(localized: "Wrote \(positions(outcome.keysWritten)) and changed the section of \(items(outcome.sectionsChanged)).")]
        if (outcome.spacersKeptVisible ?? 0) > 0 { parts.append(SpacerAssignmentResolver.notice) }
        if let backup = outcome.backupName { parts.append(String(localized: "What the bar showed before is saved as \(backup).")) }
        return parts.joined(separator: " ")
    }

    /// What Tools says after a restore: what was written, or that nothing was; what waits for its apps; and which of
    /// the backup's Visible items aren't on the bar now, with the cause only when the bar read shows it.
    static func restoreSummary(of outcome: Outcome) -> String {
        let written = String(
            localized: "Restored: wrote \(positions(outcome.keysWritten)) and changed the section of \(items(outcome.sectionsChanged))."
        )
        var parts = [outcome.changedNothing ? String(localized: "Nothing was changed.") : written]
        if (outcome.spacersKeptVisible ?? 0) > 0 { parts.append(SpacerAssignmentResolver.notice) }
        if outcome.spacersChanged == true { parts.append(String(localized: "Restored the saved spacers.")) }
        if outcome.pinnedChanged > 0 {
            parts.append(String(localized: "Changed \(pinnedApps(outcome.pinnedChanged))."))
        }
        if outcome.absent > 0 { parts.append(String(localized: "\(outcome.absent) more return with their apps.")) }
        if let names = list(outcome.inOverflow) {
            parts.append(outcome.inOverflow.count == 1 ? String(
                localized: "\(names) is in macOS’s overflow now, though it was on the menu bar in this backup: the bar has no room for it. Move other items to Hidden to make room."
            ) : String(
                localized: "\(names) are in macOS’s overflow now, though they were on the menu bar in this backup: the bar has no room for them. Move other items to Hidden to make room."
            ))
        }
        if let names = list(outcome.offBar) {
            parts.append(outcome.offBar.count == 1
                ? String(localized: "\(names) was on the menu bar in this backup but isn’t drawn there now.")
                : String(localized: "\(names) were on the menu bar in this backup but aren’t drawn there now."))
        }
        return parts.joined(separator: " ")
    }

    private static func list(_ names: [String]) -> String? {
        names.isEmpty ? nil : names.formatted(.list(type: .and))
    }

    /// "1 order position", "2 order positions" (the String Catalog's plural variants).
    static func positions(_ count: Int) -> String {
        String(localized: "\(count) order positions")
    }

    static func items(_ count: Int) -> String {
        String(localized: "\(count) items")
    }

    static func pinnedApps(_ count: Int) -> String {
        String(localized: "\(count) pinned apps")
    }
}
