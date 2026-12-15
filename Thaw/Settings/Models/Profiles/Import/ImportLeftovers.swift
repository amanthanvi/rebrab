//
//  ImportLeftovers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Names the keys of another app's preferences that no reader took, so the
/// report says everything that did not carry over. Only keys are named, never values.
nonisolated enum ImportLeftovers {
    /// The most leftover keys named one by one; the rest are counted in one entry.
    static let maxEntries = 500

    static func report(
        keys: some Collection<String>,
        consumed: Set<String>,
        isBookkeeping: (String) -> Bool,
        into report: inout Bartender7ImportReport
    ) {
        let leftovers = keys.filter { !consumed.contains($0) && !isBookkeeping($0) }.sorted()
        if leftovers.count > maxEntries {
            report.notImported(.other, "\(leftovers.count - maxEntries) more settings", reason: Bartender7ImportReason.notRecognized)
        }
        for key in leftovers.prefix(maxEntries) {
            report.notImported(.other, key.count > 120 ? String(key.prefix(120)) + "…" : key, reason: Bartender7ImportReason.notRecognized)
        }
    }
}
