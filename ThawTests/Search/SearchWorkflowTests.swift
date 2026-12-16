//
//  SearchWorkflowTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Finding items and commands", .serialized, .scratchDefaults)
struct SearchWorkflowTests {
    private func inventory(_ names: [String]) -> MenuBarItemCache {
        let items = names.map { LayoutEditorWorld.item($0) }
        Defaults.set(Dictionary(uniqueKeysWithValues: items.map { ($0.uniqueIdentifier, $0.title ?? "") }), forKey: .menuBarItemCustomNames)
        var inventory = MenuBarItemCache(displayID: nil)
        inventory[.visible] = items
        return inventory
    }

    @Test("Return picks the exact name before a longer prefix, even when the prefix is further left")
    func exactFirst() {
        let cache = inventory(["Calendar Notes", "Calendar", "Work Calendar"])
        let model = MenuBarSearchModel()
        model.searchText = "calendar"
        model.refresh(from: cache)
        #expect(model.selectedResult?.item?.title == "Calendar")
        let rows = LayoutItemList.sections(from: [.visible: cache[.visible]], order: [.visible], query: "calendar")
        #expect(rows.first?.rows.map(\.name) == ["Calendar", "Calendar Notes", "Work Calendar"])
    }

    @Test("One letter never asks for commands and covered rows cannot request them")
    func commandAdmission() {
        let cache = inventory(["Clock"])
        let model = MenuBarSearchModel()
        var requests = 0
        var checks = 0
        func canRunCommands() -> Bool {
            checks += 1
            return true
        }
        model.commandSource = {
            requests += 1
            return SearchCommand.actionCommands
        }
        for query in ["", "  ", " c "] {
            model.searchText = query
            model.refresh(from: cache, includesCommands: canRunCommands())
        }
        #expect(checks == 0)
        model.searchText = "zen"
        model.refresh(from: cache, includesCommands: false)
        #expect(requests == 0)
        model.refresh(from: cache, includesCommands: canRunCommands())
        #expect(checks == 1)
        #expect(requests == 1)
        #expect(model.results.contains { $0.command?.kind == .run(.toggleZenMode) })
    }

    @Test("A short query ignores unrelated item identifiers and agrees with Layout")
    func shortNames() {
        let cache = inventory(["Clock", "Clipboard", "Café", "Flux", "Floe"])
        let model = MenuBarSearchModel()
        model.searchText = "fl"
        model.refresh(from: cache)
        #expect(model.results.compactMap(\.item?.title).sorted() == ["Floe", "Flux"])
        model.searchText = "cafe"
        model.refresh(from: cache)
        #expect(model.selectedResult?.item?.title == "Café")
    }

    @Test("Typing reuses a screened listing until the inventory changes or the panel closes")
    func listingLifetime() {
        let model = MenuBarSearchModel()
        var cache = inventory(["Calendar", "Clock"])
        var reads = 0
        func listing() -> MenuBarItemCache {
            reads += 1
            return cache
        }
        model.refresh(from: listing())
        for query in ["c", "ca", "cal", ""] {
            model.searchText = query
            model.refresh(from: listing(), reusingInventory: true)
            #expect(model.results.contains { $0.title == "Calendar" })
        }
        #expect(reads == 1)
        cache = inventory(["Mail"])
        model.refresh(from: listing())
        #expect(model.selectedResult?.title == "Mail")
        #expect(reads == 2)
        model.dismiss(rememberQuery: true)
        model.refresh(from: listing(), reusingInventory: true)
        #expect(reads == 3)
    }

    @Test("Abbreviations, spelling mistakes and punctuation still find the intended item", arguments: [
        ("btry", "Battery"), ("batery", "Battery"), ("battrey", "Battery"), ("wifi", "Wi-Fi"), ("bluetoth", "Bluetooth"),
    ])
    func fuzzy(query: String, name: String) {
        let cache = inventory(["Clock", "Bluetooth", "Battery", "Wi-Fi"])
        let model = MenuBarSearchModel()
        model.searchText = query
        model.refresh(from: cache)
        #expect(model.selectedResult?.item?.title == name)
    }

    @Test("Closing drops names and results. Remember last search only keeps the query.", arguments: [false, true])
    func close(remembers: Bool) {
        Defaults.set(remembers, forKey: .rememberSearchQuery)
        let panel = MenuBarSearchPanel()
        panel.model.searchText = "cale"
        panel.model.refresh(from: inventory(["Calendar"]))
        #expect(panel.model.selectedResult != nil)
        panel.close()
        #expect(panel.model.results.isEmpty)
        #expect(panel.model.candidates.isEmpty)
        #expect(panel.model.selection == nil)
        #expect(panel.model.searchText == (remembers ? "cale" : ""))
    }

    @Test("A mixed result reads its actual location. Browsing already has section headings.")
    func locations() throws {
        let items = inventory(["Calendar", "Calendar Notes", "Calendar Work"])[.visible]
        var cache = MenuBarItemCache(displayID: nil)
        cache[.visible] = [items[0]]
        cache[.hidden] = [items[1]]
        cache[.alwaysHidden] = [items[2]]
        let model = MenuBarSearchModel()
        model.refresh(from: cache)
        #expect(model.canJumpBetweenSections)
        let browsing = model.results.map(MenuBarSearchAnnouncement.row)
        model.searchText = "calendar"
        model.refresh(from: cache)
        #expect(model.results.count == 3)
        #expect(!model.canJumpBetweenSections)
        #expect(!model.moveSelection(toSectionFromCurrentBy: 1))
        #expect(Set(model.results.map(MenuBarSearchAnnouncement.row)) == Set(browsing))
        let hidden = try #require(model.results.first { $0.item == items[1] })
        #expect(MenuBarSearchAnnouncement.row(hidden) == "Calendar Notes, Hidden")

        model.recents.record(items[2])
        model.searchText = ""
        model.refresh(from: cache)
        let recent = try #require(model.results.first)
        #expect(recent.item == items[2])
        #expect(MenuBarSearchAnnouncement.row(recent).contains(MenuBarSectionName.alwaysHidden.localizedName))
    }

    @Test("A single group has no next section even when it has multiple rows")
    func oneGroup() {
        let model = MenuBarSearchModel()
        model.refresh(from: inventory(["Clock", "Calendar"]))
        #expect(!model.canJumpBetweenSections)
        #expect(!model.moveSelection(toSectionFromCurrentBy: -1))
    }

    @Test("Settings finds the displayed name and keeps the English search words")
    func localizedTitle() {
        let entry = SearchEntry(
            id: "fixture",
            titleKey: "Anzeigefarbe",
            titleText: "Display color",
            descriptionText: "Color of a connected screen.",
            pane: .displays,
            sectionKey: nil,
            sectionText: nil,
            keywords: ["monitor"],
            property: nil
        )
        for word in ["Anzeigefarbe", "display color", "monitor", "connected screen"] {
            #expect(SearchQuery(word).ranked(in: [entry], by: \.searchFields).first?.id == entry.id)
        }
    }

    @Test("Settings reevaluates table and logging access even when the query stays the same")
    func settingAvailability() throws {
        let model = SearchModel()
        let gated = try #require(SearchIndex.entries.first { $0.needsLayoutTable })
        model.searchText = gated.titleText
        #expect(model.displayedGroups.flatMap(\.entries).contains { $0.id == gated.id })
        model.isLayoutTableReadable = false
        #expect(!model.displayedGroups.flatMap(\.entries).contains { $0.needsLayoutTable })
        model.isLayoutTableReadable = true
        #expect(model.displayedGroups.flatMap(\.entries).contains { $0.id == gated.id })
        let diagnostic = try #require(SearchIndex.entries.first { $0.needsDiagnosticLogging })
        Defaults.set(false, forKey: .enableDiagnosticLogging)
        model.searchText = diagnostic.titleText
        #expect(!model.displayedGroups.flatMap(\.entries).contains { $0.needsDiagnosticLogging })
        Defaults.set(true, forKey: .enableDiagnosticLogging)
        model.updateDisplayedItems()
        #expect(model.displayedGroups.flatMap(\.entries).contains { $0.id == diagnostic.id })
    }

    @Test("Settings arrows follow the visible group order, and another edit chooses the new first result")
    func settingsWalkResults() throws {
        let model = SearchModel()
        model.searchText = "layout"
        let entries = model.displayedGroups.flatMap(\.entries)
        try #require(model.displayedGroups.count > 1)
        #expect(model.highlightedID == entries.first?.id)
        #expect(model.moveHighlight(by: -1) == nil)
        for entry in entries.dropFirst() {
            #expect(model.moveHighlight(by: 1)?.id == entry.id)
        }
        #expect(model.moveHighlight(by: 1) == nil)
        #expect(model.moveHighlight(by: -1)?.id == entries[entries.count - 2].id)
        let selection = model.highlightedID
        model.updateDisplayedItems()
        #expect(model.highlightedID == selection)
        model.searchText = "privacy"
        #expect(model.highlightedID == model.displayedGroups.first?.entries.first?.id)
        model.searchText = "     "
        #expect(model.highlightedID == nil)
        #expect(model.moveHighlight(by: 1) == nil)
    }

    @Test("Settings Return uses the highlighted result's pane, section and disclosure and leaves no query")
    func settingsReturn() throws {
        let model = SearchModel()
        let navigation = AppNavigationState()
        let entry = try #require(SearchIndex.entry(withID: "appearance.shapeFill"))
        model.searchText = entry.titleText
        let entries = model.displayedGroups.flatMap(\.entries)
        let index = try #require(entries.firstIndex { $0.id == entry.id })
        if index > 0 { _ = model.moveHighlight(by: index) }
        #expect(model.openResult(model.highlightedID, in: navigation))
        #expect(navigation.settingsNavigationIdentifier == entry.pane)
        #expect(navigation.requestedSettingsRow == entry.id)
        #expect(navigation.requestedSettingsSection == entry.sectionText)
        #expect(navigation.requestedSettingsDisclosure == entry.disclosure)
        #expect(model.searchText.isEmpty && model.highlightedID == nil)
        #expect(!model.openResult(model.highlightedID, in: navigation))
    }

    @Test("A disabled result or empty search cannot redirect a late press")
    func settingsRejectsOldRow() throws {
        let model = SearchModel()
        let navigation = AppNavigationState()
        let startingPane = navigation.settingsNavigationIdentifier
        model.searchText = "profiles"
        let old = try #require(model.displayedGroups.flatMap(\.entries).first { $0.pane == .profiles })
        model.turnedOffPanes = [.profiles]
        #expect(!model.openResult(old.id, in: navigation))
        #expect(model.highlightedID != old.id)
        #expect(model.searchText == "profiles")
        model.searchText = "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"
        #expect(!model.openResult(model.highlightedID, in: navigation))
        #expect(navigation.settingsNavigationIdentifier == startingPane)
    }
}
