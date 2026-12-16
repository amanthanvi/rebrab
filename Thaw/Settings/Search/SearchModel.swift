//
//  SearchModel.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

// MARK: - SearchGroup

/// A group of search results that belong to the same settings pane.
struct SearchGroup: Identifiable {
    let pane: SettingsNavigationIdentifier
    let entries: [SearchEntry]

    var id: String {
        pane.rawValue
    }
}

/// The Settings search corpus is shared by every window. Only the query and the available panes
/// belong to a particular sidebar.
@MainActor
@Observable
final class SearchModel {
    var searchText = "" {
        didSet {
            if oldValue != searchText { highlightedID = nil }
            updateDisplayedItems()
        }
    }

    private(set) var displayedGroups = [SearchGroup]()
    private(set) var highlightedID: String?

    /// Walk the groups in display order while the search field keeps the insertion point.
    func moveHighlight(by offset: Int) -> SearchEntry? {
        let entries = displayedGroups.flatMap(\.entries)
        guard let index = entries.firstIndex(where: { $0.id == highlightedID }) else { return nil }
        let next = LauncherListStep.moved(index, by: offset, count: entries.count)
        guard next != index else { return nil }
        highlightedID = entries[next].id
        return entries[next]
    }

    /// Both Return and a click resolve the row again. A disabled setting or old
    /// button cannot navigate to the row that has since taken its place.
    @discardableResult
    func openResult(_ id: String?, in navigationState: AppNavigationState) -> Bool {
        guard let id else { return false }
        updateDisplayedItems()
        guard let entry = displayedGroups.lazy.flatMap(\.entries).first(where: { $0.id == id }) else { return false }
        SettingsSearchNavigation.selectSearchResult(entry, navigationState: navigationState, query: &searchText)
        return true
    }

    /// Ends the search for a row asked for from outside it, such as a spacer tile's Edit Spacer… (GRP-010): results would
    /// keep showing in place of the row's page, and the scroll to the row would be spent on them. A search result's own
    /// request has already cleared the query, so it changes nothing.
    func endSearch(forRowRequest row: String?) {
        guard row != nil, !searchText.isEmpty else { return }
        searchText = ""
    }

    /// Whether appState's app can read macOS's order table, as Tools' pane decides it too: asked of the app over the
    /// link in the settings process (remote), which never touches the menu bar mechanism.
    static func isLayoutTableReadable(_ appState: AppState, remote: SettingsRemote? = SettingsRemote.current) -> Bool {
        remote == nil ? MenuBarMechanism.shared.canReadTable : !appState.settings.tools.appReport.status.isLayoutTableUnreadable
    }

    /// Whether the app can read macOS's order table, which Tools' layout rows need (SettingsSidebar keeps it).
    var isLayoutTableReadable = true {
        didSet {
            guard oldValue != isLayoutTableReadable else { return }
            updateDisplayedItems()
        }
    }

    /// Pages whose module is off. The sidebar leaves them out, so search does too.
    var turnedOffPanes: Set<SettingsNavigationIdentifier> = [] {
        didSet {
            guard oldValue != turnedOffPanes else { return }
            updateDisplayedItems()
        }
    }

    private struct IndexedEntry {
        let entry: SearchEntry
        let fields: SearchFields
    }

    private static let index = SearchIndex.entries.map { entry in
        IndexedEntry(entry: entry, fields: entry.searchFields)
    }

    /// Rebuilds displayedGroups from the current searchText.
    func updateDisplayedItems() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            // The view renders the normal pane list when the query is empty, so
            // the model only ever owns filtered results.
            displayedGroups = []
            highlightedID = nil
            return
        }

        let showsLogSettings = Defaults.bool(forKey: .enableDiagnosticLogging)
        let available = Self.index.filter { item in
            let entry = item.entry
            return (showsLogSettings || !entry.needsDiagnosticLogging)
                && (isLayoutTableReadable || !entry.needsLayoutTable)
                && !turnedOffPanes.contains(entry.pane)
        }

        // The best match in each pane sets the order of the panes.
        let ranked = SearchQuery(query).ranked(in: available, by: \.fields)
        var grouped: [SettingsNavigationIdentifier: [SearchEntry]] = [:]
        var paneOrder: [SettingsNavigationIdentifier] = []
        for item in ranked {
            let pane = item.entry.pane
            if grouped[pane] == nil {
                paneOrder.append(pane)
            }
            grouped[pane, default: []].append(item.entry)
        }

        displayedGroups = paneOrder.map { pane in
            SearchGroup(pane: pane, entries: grouped[pane] ?? [])
        }
        if highlightedID == nil || !ranked.contains(where: { $0.entry.id == highlightedID }) {
            highlightedID = displayedGroups.first?.entries.first?.id
        }
    }
}
