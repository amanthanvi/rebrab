//
//  MenuBarAppImportPreview.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What the import sheet shows before anything is applied: the profiles an import
/// would add, with their sections, and what carried over and what did not.
nonisolated struct MenuBarAppImportPreview: Equatable {
    nonisolated struct ProfileRow: Identifiable, Equatable {
        let id: Int
        let name: String
        /// Whether the other app had this profile in use.
        let isSelectedInSource: Bool
        let visibleCount: Int
        let hiddenCount: Int
        let alwaysHiddenCount: Int
        let followsDisplay: Bool
        var followsDisplaySet = false

        var itemCount: Int {
            visibleCount + hiddenCount + alwaysHiddenCount
        }
    }

    nonisolated struct Group: Identifiable, Equatable {
        let area: Bartender7ImportReport.Area
        let imported: [Bartender7ImportReport.Entry]
        let notImported: [Bartender7ImportReport.Entry]

        var id: String {
            area.rawValue
        }
    }

    let source: MenuBarAppImportSource
    let profiles: [ProfileRow]
    /// Areas with anything to say, imported entries and then not-imported ones in each.
    let groups: [Group]
    let importedCount: Int
    let notImportedCount: Int
    /// The trigger drafts the import would leave for the Triggers module, switched off.
    let triggerDraftCount: Int

    init(_ result: MenuBarAppImport) {
        source = result.source
        profiles = result.bundle.entries.enumerated().map { index, entry in
            let layout = entry.profile.menuBarLayout
            // A source that set no layout leaves Rebrab's own in the profile, which is not part of the import.
            let order = result.setsLayout ? (layout.itemOrder ?? layout.savedSectionOrder) : [:]
            return ProfileRow(
                id: index,
                name: entry.profile.name,
                isSelectedInSource: result.selectedProfileIndex == index,
                visibleCount: order["visible"]?.count ?? 0,
                hiddenCount: order["hidden"]?.count ?? 0,
                alwaysHiddenCount: order["alwaysHidden"]?.count ?? 0,
                followsDisplay: entry.associatedDisplayUUID != nil,
                followsDisplaySet: entry.associatedDisplaySet != nil
            )
        }
        groups = Bartender7ImportReport.Area.allCases.compactMap { area in
            let entries = result.report.entries(in: area)
            guard !entries.isEmpty else { return nil }
            return Group(
                area: area,
                imported: entries.filter(\.outcome.isImported),
                notImported: entries.filter { !$0.outcome.isImported }
            )
        }
        triggerDraftCount = result.triggerDrafts.count
        importedCount = result.report.importedCount
        notImportedCount = result.report.notImportedCount
    }

    var profileCount: Int {
        profiles.count
    }

    /// Whether applying adds anything: a profile, or trigger drafts for the Triggers module.
    var canApply: Bool {
        !profiles.isEmpty || triggerDraftCount > 0
    }

    /// What the Import button says to VoiceOver: what it adds, by count, from this app.
    var importLabel: String {
        Self.importLabel(profiles: profileCount, triggers: triggerDraftCount, source: source.displayName)
    }

    /// What the Import button's hint says: profiles are added without being applied, and triggers are added switched off.
    var importHint: String {
        switch (profileCount > 0, triggerDraftCount > 0) {
        case (true, true): String(localized: "Adds the profiles to your profile list without applying any, and the triggers switched off")
        case (false, true): String(localized: "Adds the triggers switched off, for you to review in Rebrab's Triggers")
        default: String(localized: "Adds them to your profile list without applying any")
        }
    }

    /// "Import 2 profiles from X", "Import 3 triggers from X", or both, each inflected by its count.
    static func importLabel(profiles: Int, triggers: Int, source: String) -> String {
        func spoken(_ text: AttributedString) -> String {
            String(text.characters)
        }
        let profileText = spoken(AttributedString(localized: "^[\(profiles) profile](inflect: true)"))
        let triggerText = spoken(AttributedString(localized: "^[\(triggers) trigger](inflect: true)"))
        switch (profiles > 0, triggers > 0) {
        case (true, true): return String(localized: "Import \(profileText) and \(triggerText) from \(source)")
        case (false, true): return String(localized: "Import \(triggerText) from \(source)")
        default: return String(localized: "Import \(profileText) from \(source)")
        }
    }
}

nonisolated extension Bartender7ImportReport.Area {
    /// The heading the preview gives the area.
    var title: String {
        switch self {
        case .layout: String(localized: "Layout")
        case .presets: String(localized: "Profiles")
        case .groups: String(localized: "Groups")
        case .spacers: String(localized: "Spacers")
        case .triggers: String(localized: "Triggers")
        case .hotkeys: String(localized: "Shortcuts")
        case .behavior: String(localized: "Behavior")
        case .bartenderBar: String(localized: "Bar")
        case .styling: String(localized: "Appearance")
        case .topShelf: String(localized: "Top Shelf")
        case .widgets: String(localized: "Widgets")
        case .compatibility: String(localized: "Compatibility")
        case .other: String(localized: "Other settings")
        }
    }
}
