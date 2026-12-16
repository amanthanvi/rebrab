//
//  SearchViews.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

extension SearchModel {
    /// ThawUI already owns Find, Escape and text editing. Its search field can
    /// also forward arrow keys and Return while filtered rows are visible.
    func keyboard(for navigation: AppNavigationState) -> SettingsSearchKeyboard {
        SettingsSearchKeyboard(
            isSearching: !displayedGroups.isEmpty,
            previousLabel: "Previous search result",
            nextLabel: "Next search result",
            move: { offset in
                guard let entry = self.moveHighlight(by: offset), NSWorkspace.shared.isVoiceOverEnabled else { return }
                let title = String(localized: entry.titleKey)
                let pane = String(localized: entry.pane.localized)
                AccessibilityAnnouncements.post(String(localized: "\(title), \(pane)", comment: "Settings search result and the page containing it."))
            },
            submit: { self.openResult(self.highlightedID, in: navigation) }
        )
    }
}

/// Scrollable, grouped search results for the settings sidebar.
struct SearchResultsList: View {
    let groups: [SearchGroup]
    let highlighted: String?
    let onSelect: (SearchEntry) -> Void

    var body: some View {
        SettingsSearchResultsList(
            groups: groups,
            entries: \.entries,
            highlighted: highlighted,
            onSelect: onSelect,
            groupTitle: { Text($0.pane.localized) },
            result: { entry in
                SettingsSearchResultText(
                    title: Text(entry.titleKey),
                    section: entry.sectionKey.map { Text($0) },
                    detail: entry.descriptionText.map { Text($0) }
                )
            },
            // The same glyph the sidebar row shows, so a result group names its pane the way the sidebar does.
            groupIcon: { $0.pane.iconResource.image }
        )
    }
}

/// Empty state shown when a query returns no matches.
struct SearchEmptyView: View {
    /// The query that came up empty, quoted back so the reader can see
    /// what was actually searched, typos included.
    var query: String = ""

    var body: some View {
        NoMatchesState(
            query: query,
            title: { "No settings match “\($0)”" },
            emptyQueryTitle: "No settings found",
            caption: "Try a shorter or broader term."
        )
    }
}
