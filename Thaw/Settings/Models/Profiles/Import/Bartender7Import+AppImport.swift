//
//  Bartender7Import+AppImport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

nonisolated extension Bartender7Import {
    /// The import as the profile flow takes it. The profiles carry over by themselves, and the trigger drafts go to the Triggers
    /// module, switched off, once they are added (ImportedTriggerDraftsWriter). Compatibility mode's originals have no write
    /// step yet, so the report says they were read but not applied.
    func appImport(as source: MenuBarAppImportSource) -> MenuBarAppImport {
        var report = report
        report.markNotApplied(
            where: { $0.area == .compatibility },
            reason: Bartender7ImportReason.notApplied
        )
        return MenuBarAppImport(
            source: source, bundle: bundle, selectedProfileIndex: selectedProfileIndex, report: report, triggerDrafts: triggers
        )
    }
}
