//
//  SpacerTileMenuTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// GRP-010: a spacer's tile in Layout edits and removes that spacer, as its row in Layout › Spacers does.
///
/// The spacers are real, on the test run's own stand-in bar (`OwnStatusBar`). Every item here has window 0, which no window
/// has (`windowServerID` is nil for it), so only the tag can make one a spacer.
@MainActor
@Suite("A spacer's tile edits and removes it", .serialized, .scratchDefaults)
struct SpacerTileMenuTests {
    private let world = LayoutEditorWorld()
    private var spacers: MenuBarSpacerManager { world.appState.spacerManager }

    private static let edit = String(localized: "Edit Spacer…")
    private static let remove = MenuBarSpacerManager.removeActionName

    private static func tile(_ tag: MenuBarItemTag) -> MenuBarItem {
        MenuBarItem(
            tag: tag, windowID: 0, ownerPID: ProcessInfo.processInfo.processIdentifier, sourcePID: nil,
            bounds: CGRect(x: 100, y: 0, width: 40, height: 24), title: tag.title, isOnScreen: true
        )
    }

    /// The tile a spacer gets: Rebrab's own item, titled with the spacer's autosave name.
    private static func tile(spacer id: UUID) -> MenuBarItem {
        tile(MenuBarItemTag(
            namespace: .string(ThawMenuBarIdentity.bundleIdentifier),
            title: MenuBarSpacerManager.autosavePrefix + id.uuidString,
            instanceIndex: 0
        ))
    }

    /// A new spacer's id.
    private func addSpacer() throws -> UUID {
        spacers.addSpacer()
        return try #require(spacers.spacers.last?.id)
    }

    private func removeAll() {
        for spacer in spacers.spacers {
            spacers.removeSpacer(id: spacer.id)
        }
    }

    private func titles(for item: MenuBarItem) -> [String] {
        world.seat([item])
        let menu = LayoutBarItemMenu.menu(subject: .item(item), section: .visible, orderedItems: [item], appState: world.appState)
        return menu?.items.map(\.title) ?? []
    }

    /// The menu a tile gets, with Simple Mode as given.
    private func menu(for item: MenuBarItem, simpleMode: Bool = false) throws -> NSMenu {
        world.appState.settings.general.simpleMode = simpleMode
        world.seat([item])
        return try #require(LayoutBarItemMenu.menu(subject: .item(item), section: .visible, orderedItems: [item], appState: world.appState))
    }

    @Test("Only a spacer's tile offers Edit Spacer… and Remove Spacer, first")
    func entriesOnlyForASpacer() throws {
        defer { removeAll() }
        let id = try addSpacer()
        world.appState.settings.general.simpleMode = false

        let spacerTitles = titles(for: Self.tile(spacer: id))
        #expect(Array(spacerTitles.prefix(2)) == [Self.edit, Self.remove])

        let others = [
            LayoutEditorWorld.item("Alpha"),
            // A spacer's name on another app's item.
            Self.tile(MenuBarItemTag(namespace: .string("com.example.other"), title: MenuBarSpacerManager.autosavePrefix + id.uuidString, instanceIndex: 0)),
            Self.tile(spacer: UUID()),
        ]
        for item in others {
            let other = titles(for: item)
            #expect(!other.contains(Self.edit), "\(item.tag)")
            #expect(!other.contains(Self.remove), "\(item.tag)")
        }
    }

    @Test("In Simple Mode, whose Settings has no Layout page, a spacer's tile offers Remove Spacer but not Edit Spacer…")
    func noEditInSimpleMode() throws {
        defer { removeAll() }
        let id = try addSpacer()
        let entries = try menu(for: Self.tile(spacer: id), simpleMode: true).items.map(\.title)
        #expect(entries.first == Self.remove)
        #expect(!entries.contains(Self.edit))
        world.appState.settings.general.simpleMode = false
    }

    @Test("Remove Spacer on a middle spacer is one undo step; Undo puts it back in its slot, saved place, colour and content")
    func removeIsUndoable() throws {
        defer { removeAll() }
        let first = try addSpacer(), middle = try addSpacer(), last = try addSpacer()
        spacers.setWidth(64, for: middle)
        spacers.setColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1), for: middle)
        spacers.setContent(.text("Mid"), for: middle, undoManager: nil)
        let place = MenuBarSpacerManager.autosavePrefix + middle.uuidString
        ControlItemDefaults[.preferredPosition, place] = CGFloat(4321)
        let before = spacers.spacers
        let undoManager = world.appState.layoutUndo
        undoManager.removeAllActions()
        undoManager.groupsByEvent = false
        defer { undoManager.groupsByEvent = true }

        let menu = try menu(for: Self.tile(spacer: middle))
        let index = menu.indexOfItem(withTitle: Self.remove)
        try #require(index >= 0)
        undoManager.beginUndoGrouping()
        menu.performActionForItem(at: index)
        undoManager.endUndoGrouping()

        #expect(spacers.spacers.map(\.id) == [first, last])
        #expect(ControlItemDefaults[.preferredPosition, place] as CGFloat? == nil, "removal clears its saved place")
        #expect(undoManager.undoActionName == Self.remove)
        undoManager.undo()
        #expect(spacers.spacers == before, "back in the middle, with its width, colour and content")
        #expect(ControlItemDefaults[.preferredPosition, place] as CGFloat? == 4321)
        undoManager.redo()
        #expect(spacers.spacers.map(\.id) == [first, last])
    }

    @Test("A menu built for a spacer that has since gone removes nothing, and leaves no undo step")
    func staleMenuRemovesNothing() throws {
        defer { removeAll() }
        let kept = try addSpacer(), gone = try addSpacer()
        let menu = try menu(for: Self.tile(spacer: gone))
        spacers.removeSpacer(id: gone)
        let undoManager = world.appState.layoutUndo
        undoManager.removeAllActions()

        menu.performActionForItem(at: menu.indexOfItem(withTitle: Self.remove))

        #expect(spacers.spacers.map(\.id) == [kept])
        #expect(!undoManager.canUndo)
    }

    @Test("Edit Spacer… asks Settings for Layout's Spacers tab at that spacer's row")
    func editRequestsTheRow() throws {
        defer { removeAll() }
        let navigation = world.appState.navigationState
        let id = try addSpacer()
        #expect(LayoutBarItemMenu.requestSpacerRow(id, spacers: spacers, navigationState: navigation))

        #expect(navigation.settingsNavigationIdentifier == .menuBarLayout)
        #expect(navigation.requestedSettingsDisclosure == .layoutSpacers)
        #expect(navigation.requestedSettingsRow == MenuBarSpacer.rowID(id))
        #expect(LayoutDetailTab.tab(for: navigation.requestedSettingsDisclosure) == .spacers)
    }

    @Test("A row asked for from outside a Settings search ends it, so the Spacers page shows to scroll to")
    func rowRequestEndsSearch() {
        let search = SearchModel()
        search.searchText = "spacer"
        search.endSearch(forRowRequest: nil)
        #expect(search.searchText == "spacer", "no request, no change")
        search.endSearch(forRowRequest: MenuBarSpacer.rowID(UUID()))
        #expect(search.searchText.isEmpty)
    }

    @Test("A tile's tag finds every spacer, and nothing else")
    func lookupFindsEverySpacerOnly() throws {
        defer { removeAll() }
        let ids = try (0 ..< 3).map { _ in try addSpacer() }
        #expect(ids.map { spacers.spacerID(for: Self.tile(spacer: $0)) } == ids)

        let own = ThawMenuBarIdentity.bundleIdentifier
        let prefix = MenuBarSpacerManager.autosavePrefix
        let removed = try addSpacer()
        spacers.removeSpacer(id: removed)
        let nothing: [MenuBarItemTag] = [
            MenuBarItemTag(namespace: .string("com.example.alpha"), title: "Alpha", instanceIndex: 0),
            // Another app's item with a spacer's name, or untitled.
            MenuBarItemTag(namespace: .string("com.example.other"), title: prefix + ids[0].uuidString, instanceIndex: 0),
            MenuBarItemTag(namespace: .string("com.example.other"), title: "Item-0", instanceIndex: 0),
            // Rebrab's own, but no spacer's: not an id, an id of no spacer, a removed spacer's, a folder's, a control item's.
            MenuBarItemTag(namespace: .string(own), title: prefix + "Item-0", instanceIndex: 0),
            MenuBarItemTag(namespace: .string(own), title: prefix + UUID().uuidString, instanceIndex: 0),
            MenuBarItemTag(namespace: .string(own), title: prefix + removed.uuidString, instanceIndex: 0),
            MenuBarItemTag(namespace: .string(own), title: GroupFolders.autosavePrefix + ids[0].uuidString, instanceIndex: 0),
            .visibleControlItem,
        ]
        for tag in nothing {
            #expect(spacers.spacerID(for: Self.tile(tag)) == nil, "\(tag)")
        }
    }

    @Test("Rebrab's own untitled tile (Item-0) gets no spacer actions: its window can't say which spacer it is")
    func untitledTileGetsNothing() throws {
        defer { removeAll() }
        _ = try addSpacer()
        let untitled = Self.tile(MenuBarItemTag(namespace: .string(ThawMenuBarIdentity.bundleIdentifier), title: "Item-0", instanceIndex: 0))

        #expect(spacers.spacerID(for: untitled) == nil)
        let entries = try menu(for: untitled).items.map(\.title)
        #expect(!entries.contains(Self.edit))
        #expect(!entries.contains(Self.remove))
    }

    @Test("Edit Spacer… for a spacer gone since its menu was built asks Settings for nothing")
    func staleEditRequestsNothing() throws {
        defer { removeAll() }
        let gone = try addSpacer()
        spacers.removeSpacer(id: gone)
        let navigation = world.appState.navigationState
        SettingsSearchNavigation.selectSidebarPane(.general, navigationState: navigation)

        // The entry's own first step; it opens Settings only when this asked.
        #expect(!LayoutBarItemMenu.requestSpacerRow(gone, spacers: spacers, navigationState: navigation))

        #expect(navigation.settingsNavigationIdentifier == .general)
        #expect(navigation.requestedSettingsRow == nil)
        #expect(navigation.requestedSettingsDisclosure == nil)
    }

    @Test("A row request waits while search results show, and is spent once they're gone")
    func requestWaitsOutResults() {
        let row = MenuBarSpacer.rowID(UUID())
        #expect(!SettingsSearchScroller.spends(row, requested: row, showingResults: true))
        #expect(SettingsSearchScroller.spends(row, requested: row, showingResults: false))
        #expect(!SettingsSearchScroller.spends(row, requested: "layout.spacers", showingResults: false), "a newer request")
    }
}
