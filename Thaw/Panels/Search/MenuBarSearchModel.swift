//
//  MenuBarSearchModel.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Observation
import SwiftUI
import ThawUI

/// The search panel keeps the query, visible rows, selection and any rename together.
@MainActor
@Observable
final class MenuBarSearchModel {
    /// Identifies a row: a menu bar item, whose window ID tells two items with one tag apart, or a
    /// command by its own identifier. The name predates commands.
    enum ItemID: Hashable {
        case item(tag: MenuBarItemTag, windowID: CGWindowID?)
        case command(String)

        init(tag: MenuBarItemTag, windowID: CGWindowID?) {
            self = .item(tag: tag, windowID: windowID)
        }

        init(_ item: MenuBarItem) {
            self.init(tag: item.tag, windowID: item.windowID)
        }

        /// The item's tag, nil for a command.
        var tag: MenuBarItemTag? {
            if case let .item(tag, _) = self { tag } else { nil }
        }

        /// The item's window, nil for a command or an item the row did not know a window for.
        var windowID: CGWindowID? {
            if case let .item(_, windowID) = self { windowID } else { nil }
        }
    }

    /// Text currently typed into the search field.
    var searchText = "" {
        didSet {
            trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if oldValue != searchText, notchScopes.requiresExplicitSearch {
                notchScopes.discardDraftResults()
                results = []
                resultsQuery = nil
                selection = nil
                announcedRow = nil
            }
        }
    }

    private(set) var trimmedQuery = ""

    /// A row action can search an intermediate edit before SwiftUI sees it. Even if the
    /// field returns to its old text, the next draw must reconcile that search.
    var immediateSearchRevision = 0

    /// What Return would do to the highlighted item given the modifiers held now, so the footer can say so.
    var returnActivation = SearchActivation.click

    /// What the list shows for searchText.
    var results = [MenuBarSearchResult]()

    /// A disappearing automation must not transfer Return to a different action.
    /// Keep the list unselected until the user navigates or edits the query.
    @ObservationIgnored private var awaitingManualSelection = false

    /// The highlighted row, if there is one. While the panel is shown the highlighted item is outlined on the real menu bar.
    var selection: ItemID? {
        didSet {
            if selection != nil { awaitingManualSelection = false }
            if oldValue != selection {
                if notchScopes.pasteTask != nil { notchScopes.cancelPaste() }
                spotlight.select(identifier: highlightedItemIdentity)
            }
        }
    }

    /// Outlines the highlighted row's real item while Search is presented (see SearchSpotlight).
    @ObservationIgnored var spotlight = SearchSpotlight()

    /// The identity of the highlighted row's item, nil for a row that is not an item.
    var highlightedItemIdentity: String? {
        selectedResult?.item?.uniqueIdentifier
    }

    /// An inline rename in progress. Bundling the target and the draft into
    /// one value means a draft can never outlive the row it belongs to.
    struct RenameSession: Equatable {
        /// Tag of the item being renamed.
        let tag: MenuBarItemTag

        /// Window the rename was started from, when the row knew it. Lookups
        /// prefer this over the tag, which can be ambiguous.
        let windowID: CGWindowID?

        /// Text typed so far, not yet committed.
        var draft: String

        /// Whether this session is renaming item.
        func targets(_ item: MenuBarItem) -> Bool {
            tag == item.tag && windowID == item.windowID
        }
    }

    /// The rename in progress, or nil while nothing is being renamed.
    var renameSession: RenameSession?

    /// The displayed order changed without republishing the item cache.
    var listingRevision = 0

    var isBarUnreachable = false

    @ObservationIgnored private var snapshot: MenuBarSearchInventory?

    var candidates: [PaletteCandidate] {
        snapshot?.candidates ?? []
    }

    /// A rename or a scope change invalidates a listing even if no item moved.
    func invalidateCandidates() {
        snapshot = nil
    }

    /// Compare the screened listing, not just the published items. Relocking a section or
    /// moving an item behind a lock can leave the published cache unchanged.
    private func searchInventory(for cache: MenuBarItemCache) -> MenuBarSearchInventory {
        let names = MenuBarItemDisplayName.customNames()
        if let snapshot, snapshot.cache == cache, snapshot.customNames == names { return snapshot }
        let fresh = MenuBarSearchInventory(cache, customNames: names)
        snapshot = fresh
        return fresh
    }

    /// Recently opened items, listed on top while nothing is typed.
    @ObservationIgnored
    let recents: MenuBarSearchRecents

    /// An empty query is a populated browse list. Nil means no list has been built for this showing.
    @ObservationIgnored private var resultsQuery: String? {
        didSet { if oldValue != resultsQuery { announcedRow = nil } }
    }

    /// The row navigation last announced for this query. A relist can remove it
    /// before the view decides whether to announce the new result count.
    @ObservationIgnored var announcedRow: ItemID?

    /// A row that survived the refresh needs no repeat. If it disappeared, correct the
    /// announcement once, even in the empty field's browse list.
    func takeResultAnnouncement(requested: Bool) -> Bool {
        guard !needsQueryRefresh else { return false }
        if let announcedRow {
            guard selection != announcedRow else { return false }
            self.announcedRow = nil
            if !results.contains(where: { $0.id == announcedRow }) { return true }
        }
        return requested && (!trimmedQuery.isEmpty || notchScopes.clipboardProvider != nil)
    }

    /// A row key can arrive before the view observes the field edit.
    var needsQueryRefresh: Bool {
        resultsQuery != trimmedQuery
    }

    /// Whether Accessibility is granted, which decides between the list and its explanation. A closure
    /// so a test host, which has no grant, can render the list.
    @ObservationIgnored
    var isAccessibilityTrusted: () -> Bool = { AXHelpers.isProcessTrusted() }

    /// The profiles, actions and apps the field also finds, nil where the panel has none to offer.
    /// A closure so each keystroke reads the profiles and apps as they are now.
    @ObservationIgnored
    var commandSource: (() -> [SearchCommand])?

    /// The notch module scopes, one of which the field may search instead of the menu bar.
    let notchScopes = NotchSearchScopes()

    /// The entered notch scope's ID, nil while the field searches the menu bar.
    var notchScope: String? {
        notchScopes.activeID
    }

    init(recents: MenuBarSearchRecents = MenuBarSearchRecents()) {
        self.recents = recents
        notchScopes.onResultsChange = { [weak self] in self?.showNotchScopeRows() }
    }

    /// The hosting view stays alive between showings. Drop its copies of item names and
    /// provider results even when the user wants to keep their general search text.
    func dismiss(rememberQuery: Bool) {
        spotlight.dismiss()
        let forget = notchScopes.isActive || !rememberQuery
        notchScopes.leave()
        if forget { searchText = "" }
        results = []
        resultsQuery = nil
        selection = nil
        renameSession = nil
        returnActivation = .click
        isBarUnreachable = false
        commandSource = nil
        invalidateCandidates()
    }

    // MARK: Results

    /// With nothing typed: recents, then each section's items in menu bar order.
    /// A new query selects its best match. Refreshing the same query keeps a surviving selection.
    func refresh(
        from inventory: @autoclosure () -> MenuBarItemCache,
        sections: [MenuBarSection.Name] = MenuBarSection.Name.allCases,
        includesCommands: @autoclosure () -> Bool = true,
        reusingInventory: Bool = false
    ) {
        if notchScope != nil {
            let query = trimmedQuery
            if notchScopes.search(query) {
                resultsQuery = query
                invalidateCandidates()
                showNotchScopeRows()
                return
            }
            // The scope's module stopped, which ended the scope. What was typed was meant for it.
            searchText = ""
        }
        let query = trimmedQuery
        let listing = reusingInventory ? snapshot : nil
        let snapshot = listing ?? searchInventory(for: inventory())
        let fresh: [MenuBarSearchResult]
        if query.isEmpty {
            fresh = snapshot.grouped(recents.resolve(in: snapshot.cache), sections: sections)
        } else {
            let search = SearchQuery(query)
            fresh = Self.matches(
                items: search.ranked(in: snapshot.candidates, by: \.fields),
                commands: SearchCommand.results(matching: search, in: includesCommands() ? commandSource?() ?? [] : [])
            )
        }
        // A moved item slides to its new section; typing still swaps the list at once.
        let sameQuery = query == resultsQuery
        let wasAutomation = sameQuery && selectedResult?.command?.group == .automations
        resultsQuery = query
        if Self.isRearrangement(from: results, to: fresh, sameQuery: sameQuery) {
            withThawAnimation(ThawMotion.settle) { results = fresh }
        } else {
            results = fresh
        }
        // A new query starts at the best match. A second refresh of the same query
        // must keep any keyboard move already made before the view caught up.
        if wasAutomation, selectedIndex == nil {
            awaitingManualSelection = true
            selection = nil
        } else if sameQuery {
            revalidateSelection()
        } else {
            selectFirstRow()
        }
        endRenameIfRowGone()
    }

    /// While a scope is entered the list holds its results alone.
    private func showNotchScopeRows() {
        if !notchScopes.isActive {
            // A late answer retired an unavailable provider. Its draft cannot reach general search.
            searchText = ""
            resultsQuery = nil
        }
        awaitingManualSelection = false
        results = notchScopes.rows
        revalidateSelection()
    }

    /// A rename whose row left the list has no field to type into, so it ends
    /// and the query field gets the keyboard back.
    private func endRenameIfRowGone() {
        guard let session = renameSession, !results.contains(where: { $0.item.map(session.targets) ?? false }) else {
            return
        }
        renameSession = nil
    }

    /// Whether the same query brought back the same rows reordered or regrouped, as after a move.
    static func isRearrangement(
        from old: [MenuBarSearchResult],
        to new: [MenuBarSearchResult],
        sameQuery: Bool = true
    ) -> Bool {
        guard sameQuery, old.count == new.count else { return false }
        if old.elementsEqual(new, by: { $0.id == $1.id && $0.section == $1.section }) { return false }
        return Set(old.map(\.id)) == Set(new.map(\.id))
    }

    /// The rows for a query: the ranked items, then the commands grouped under their headings. With
    /// no command matching, the items stand alone with no heading, as ranked matches always did.
    static func matches(items: [PaletteCandidate], commands: [SearchCommand]) -> [MenuBarSearchResult] {
        let heading = commands.isEmpty ? nil : itemsHeading
        let itemRows = items.map { MenuBarSearchResult(candidate: $0, section: heading) }
        return itemRows + commands.map { MenuBarSearchResult(command: $0, section: $0.group.title) }
    }

    /// The heading over the item matches while commands are listed beneath them.
    static var itemsHeading: String {
        String(localized: "Menu Bar Items", comment: "Search results heading over the menu bar items that match.")
    }

    // MARK: Selection

    /// The highlighted row's position in results, if it is listed.
    var selectedIndex: Int? {
        results.firstIndex { $0.id == selection }
    }

    /// The highlighted row, if it is listed.
    var selectedResult: MenuBarSearchResult? {
        selectedIndex.map { results[$0] }
    }

    func selectFirstRow() {
        awaitingManualSelection = false
        selection = results.first?.id
    }

    /// Moves the highlight to the first row once its own row is gone.
    func revalidateSelection() {
        if !awaitingManualSelection, selectedIndex == nil {
            selectFirstRow()
        }
    }

    /// Tab's jump to the next or previous section's first row, wrapping.
    /// Ranked matches have no sections, so it does nothing then.
    /// Without wraps, a step past either end leaves the highlight alone and returns false.
    @discardableResult
    func moveSelection(
        toSectionFromCurrentBy step: Int,
        wraps: Bool = true,
        allowing canSelect: (MenuBarSearchResult) -> Bool = { _ in true }
    ) -> Bool {
        let starts = sectionStarts
        guard results.first?.section != nil, starts.count > 1 else {
            return false
        }
        let index = selectedIndex ?? 0
        var section = starts.lastIndex { $0 <= index } ?? 0
        // A grant can expire before redraw. Skip unavailable rows and whole sections,
        // stopping before a wrap would bring us back to the current section.
        for _ in 1 ..< starts.count {
            let next = section + step
            guard wraps || starts.indices.contains(next) else { return false }
            section = (next % starts.count + starts.count) % starts.count
            let end = section + 1 < starts.count ? starts[section + 1] : results.endIndex
            if let row = results[starts[section] ..< end].first(where: canSelect) {
                selection = row.id
                return true
            }
        }
        return false
    }

    /// Each section's first row, in order: headings start where the section changes.
    private var sectionStarts: [Int] {
        results.indices.filter { $0 == 0 || results[$0].section != results[$0 - 1].section }
    }

    /// Whether the results have more than one titled section to jump between.
    var canJumpBetweenSections: Bool {
        guard let first = results.first?.section else { return false }
        return results.contains { $0.section != first }
    }

    /// Moves the highlight by delta rows, held to the rows there are. With no
    /// highlight, any move starts at the first row.
    @discardableResult
    func moveSelection(by delta: Int, allowing canSelect: (MenuBarSearchResult) -> Bool = { _ in true }) -> Bool {
        guard !results.isEmpty else { return false }
        let target = selectedIndex.map { LauncherListStep.moved($0, by: delta, count: results.count) } ?? 0
        // A blocked step leaves Return on the row the user last heard.
        guard canSelect(results[target]) else { return false }
        selection = results[target].id
        return true
    }
}
