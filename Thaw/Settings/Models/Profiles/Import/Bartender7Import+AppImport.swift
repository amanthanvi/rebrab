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

nonisolated extension MenuBarAppImport {
    /// The profile writer assigns fresh IDs. Never queue a preview ID, a source ID, or a match by name.
    /// A missing or inconsistent reply leaves independent item rules intact.
    func resolvedDrafts(profileIDs: [UUID]?, added: Int) -> [Bartender7TriggerDraft] {
        let entries = bundle.entries
        let ids = profileIDs ?? []
        let complete = !ids.isEmpty && ids.count == entries.count && ids.count == added && Set(ids).count == ids.count
        return triggerDrafts.compactMap { draft in
            guard case let .switchProfile(temporaryID, _, restore) = draft.action else { return draft }
            guard complete, let index = entries.firstIndex(where: { $0.profile.id == temporaryID }) else { return nil }
            var resolved = draft
            resolved.action = .switchProfile(profileID: ids[index], name: entries[index].profile.name, restorePrevious: restore)
            return resolved
        }
    }
}
