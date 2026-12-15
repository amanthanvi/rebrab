//
//  LayoutItemList.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// One item in the Layout window's list.
struct LayoutItemListRow: Identifiable, Equatable {
    let id: String
    let item: MenuBarItem
    let name: String
    /// Search can match the owner even if a system process name would clutter the list.
    let owner: String?
    let section: MenuBarSectionName

    var ownerName: String? {
        guard let bundleID = item.tag.namespace.bundleIdentifier, !SharedConstants.isAppleBundleIdentifier(bundleID) else { return nil }
        return owner
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.owner == rhs.owner && lhs.section == rhs.section
    }
}

/// One section's rows in the order its bar shows them, or, with a query, every match ranked as search ranks it.
struct LayoutItemListSection: Identifiable, Equatable {
    /// Nil for the ranked matches, which have no heading.
    let name: MenuBarSectionName?
    let rows: [LayoutItemListRow]

    var id: String {
        name?.rawValue ?? "matches"
    }
}

/// Which sections the list shows.
enum LayoutItemListScope: String, CaseIterable, Hashable {
    case all, visible, hidden, alwaysHidden

    var section: MenuBarSectionName? {
        switch self {
        case .all: nil
        case .visible: .visible
        case .hidden: .hidden
        case .alwaysHidden: .alwaysHidden
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .visible: "Visible"
        case .hidden: "Hidden"
        case .alwaysHidden: "Always Hidden"
        }
    }

    /// All, then each enabled section.
    static func offered(enabled: [MenuBarSectionName]) -> [Self] {
        allCases.filter { $0.section.map(enabled.contains) ?? true }
    }
}

/// The rows the Layout window lists: the items a drag in the bars can pick up, each once.
@MainActor
enum LayoutItemList {
    /// The enabled sections' rows from the same source the bars read, as the Layout host presentationID sees them.
    static func sections(
        appState: AppState,
        query: String,
        search: LayoutItemSearch = LayoutItemSearch(),
        scope: LayoutItemListScope = .all,
        presentationID: UUID? = nil
    ) -> [LayoutItemListSection] {
        sections(
            from: items(appState: appState, presentationID: presentationID),
            order: enabledSections(appState: appState),
            query: query,
            scope: scope,
            appState: appState,
            search: search
        )
    }

    /// The sections that are switched on, in the bars' order.
    static func enabledSections(appState: AppState) -> [MenuBarSectionName] {
        MenuBarSectionName.allCases.filter { appState.menuBarManager.section(withName: $0)?.isEnabled == true }
    }

    /// Each enabled section's items, read from one projection of the item cache.
    static func items(appState: AppState, presentationID: UUID? = nil) -> [MenuBarSectionName: [MenuBarItem]] {
        // Shown only: a section locked for this host lists nothing (MB-SEC-056, 06#8). Moves read the full inventory.
        let inventory = DisplayedItemInventory.screenedCache(appState: appState, presentationID: presentationID)
        return Dictionary(uniqueKeysWithValues: enabledSections(appState: appState).map { section in
            (section, LayoutDisplayedItems.editorItems(in: section, from: inventory, appState: appState))
        })
    }

    /// Without a query, the sections in order with their rows in bar order. With one, a single
    /// unheaded run of the matches, ranked by search's matcher and ranker. Scope keeps one section.
    /// With appState, a folder icon's row is named from its group as the tile is (`GroupFolders.shownName`).
    static func sections(
        from items: [MenuBarSectionName: [MenuBarItem]],
        order: [MenuBarSectionName],
        query: String,
        scope: LayoutItemListScope = .all,
        appState: AppState? = nil,
        search: LayoutItemSearch = LayoutItemSearch()
    ) -> [LayoutItemListSection] {
        let shown = order.filter { scope.section == nil || scope.section == $0 }
        let names = MenuBarItemDisplayName.customNames()
        let row = { (item: MenuBarItem, section: MenuBarSectionName) in Self.row(item, in: section, customNames: names, appState: appState) }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else {
            search.clear()
            return shown.compactMap { section in
                let rows = (items[section] ?? []).map { row($0, section) }
                return rows.isEmpty ? nil : LayoutItemListSection(name: section, rows: rows)
            }
        }
        let rows = shown.flatMap { section in (items[section] ?? []).map { row($0, section) } }
        let ranked = search.matches(needle, in: rows)
        return ranked.isEmpty ? [] : [LayoutItemListSection(name: nil, rows: ranked)]
    }

    private static func row(_ item: MenuBarItem, in section: MenuBarSectionName, customNames: [String: String], appState: AppState?) -> LayoutItemListRow {
        let name = GroupFolders.shownName(of: item, appState: appState) ?? MenuBarItemDisplayName.displayName(for: item, customNames: customNames)
        let owner = MenuBarItemDisplayName.ownerName(for: item)
        return LayoutItemListRow(id: item.uniqueIdentifier, item: item, name: name, owner: owner == name ? nil : owner, section: section)
    }

    /// The row after or before current among rows, held to the ends; the first row when nothing is current.
    static func step(from current: String?, by delta: Int, in rows: [LayoutItemListRow]) -> LayoutItemListRow? {
        guard !rows.isEmpty else { return nil }
        guard let current, let index = rows.firstIndex(where: { $0.id == current }) else { return rows.first }
        return rows[max(0, min(index + delta, rows.count - 1))]
    }

    /// Where the keyboard's next step starts: the row the keys last landed on, as in Finder. The anchor
    /// starts it once something else has changed the selection since.
    static func stepStart(head: (id: String, atChangeCount: Int)?, anchor: String?, changeCount: Int) -> String? {
        guard let head, head.atChangeCount == changeCount else {
            return anchor
        }
        return head.id
    }

    /// A click on a row. Shift extends only across the rows the list shows, so a filter's hidden
    /// rows are never selected or carried by a following move. The other clicks act on the one row.
    static func click(
        _ row: LayoutItemListRow,
        kind: LayoutSelection.Click,
        shownRowIDs: () -> Set<String>,
        selection: LayoutSelectionModel
    ) {
        selection.click(row.id, in: row.section, kind: kind, among: kind == .extend ? shownRowIDs() : nil)
    }
}

/// Each Layout pane keeps only its current filter. Reuse the text across keystrokes and the
/// ranking across redraws. Always return the current items, even when only a window ID changed.
@MainActor
final class LayoutItemSearch {
    private var indexedRows = [LayoutItemListRow]()
    private var fields = [SearchFields]()
    private var query: String?
    private var matches = [Int]()

    func clear() {
        indexedRows = []
        fields = []
        matches = []
        query = nil
    }

    func matches(_ text: String, in rows: [LayoutItemListRow]) -> [LayoutItemListRow] {
        if rows != indexedRows {
            indexedRows = rows
            fields = rows.map { PaletteCandidate.searchFields(name: $0.name, owner: $0.owner, identifier: $0.id) }
            query = nil
        }
        if query != text {
            matches = SearchQuery(text).ranked(in: Array(rows.indices)) { fields[$0] }
            query = text
        }
        return matches.map { rows[$0] }
    }
}

/// The Layout window's measures, so the list and the bars both keep a usable width.
nonisolated enum LayoutDashboardMetrics {
    /// The list is a sidebar; the editor takes the rest of the window.
    static let listMinWidth: CGFloat = 380
    static let listIdealWidth: CGFloat = 460
    static let listMaxWidth: CGFloat = 600
    static let editorMinWidth: CGFloat = 440
    /// The bars span the window, so the window is as wide as the list and the editor below them.
    static let windowMinSize = NSSize(width: listMinWidth + editorMinWidth + 48, height: barsHeight(sections: 3) + 340)
    /// The bars' pane fits its sections: each is a heading and a bar, plus the hint,
    /// the form's insets and the toolbar the content runs under.
    static func barsHeight(sections: Int) -> CGFloat {
        CGFloat(max(sections, 1)) * 80 + 90
    }

    /// Large rows, so a long list of small menu bar pictures stays easy to read and click.
    static let rowHeight: CGFloat = 44
    /// Wide pictures such as the clock scale down into it, so names line up.
    static let pictureColumnWidth: CGFloat = 72
    /// A real menu bar's glyph height, larger than search's rows.
    static let pictureHeight: CGFloat = 22
    static let checkboxColumnWidth: CGFloat = 24
    /// The space a row drop opens above the row it lands before.
    static let dropGap: CGFloat = 16
}
