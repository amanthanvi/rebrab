//
//  LayoutBarItemMenuActionTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

/// The layout editor menu's group entries, chosen and read back through the group manager.
/// Only entries that change stored groups run here; none of them moves an item.
@MainActor
@Suite("Layout bar item menu actions", .serialized, .scratchDefaults)
struct LayoutBarItemMenuActionTests {
    private typealias World = LayoutEditorWorld

    private static func pair() -> [MenuBarItem] {
        ["One", "Two"].map {
            World.item(MenuBarItemTag(namespace: .string("com.example.Pair"), title: $0, instanceIndex: 0))
        }
    }

    private func menu(_ subject: LayoutBarItemMenu.Subject, _ ordered: [MenuBarItem], _ world: World) throws -> NSMenu {
        try #require(LayoutBarItemMenu.menu(subject: subject, section: .visible, orderedItems: ordered, appState: world.appState))
    }

    private func choose(_ entry: NSMenuItem?) throws {
        let entry = try #require(entry as? ClosureMenuItem)
        _ = entry.target?.perform(entry.action)
    }

    private func entry(_ menu: NSMenu, titled title: String) -> NSMenuItem? {
        menu.items.first { $0.title == title }
    }

    @Test("Choosing a partner under Group With stores a group of the two")
    func groupWithPartner() throws {
        let world = World()
        let alpha = World.item("Alpha")
        let beta = World.item("Beta")
        let ordered = [alpha, beta]
        let built = try menu(.item(alpha), ordered, world)

        try choose(entry(built, titled: String(localized: "Group With"))?.submenu?.items.first)

        let groups = world.appState.itemGroupManager.resolvedGroups(for: ordered)
        try #require(groups.count == 1)
        guard case .user = groups[0].origin else {
            Issue.record("a chosen pairing is stored as a user group")
            return
        }
        #expect(groups[0].memberIndices == [0, 1])
    }

    @Test("Adding to an app's automatic group stores it with the new member")
    func addToAutomaticGroup() throws {
        let world = World()
        let alpha = World.item("Alpha")
        let ordered = Self.pair() + [alpha]
        let built = try menu(.item(alpha), ordered, world)

        try choose(entry(built, titled: String(localized: "Add to Group"))?.submenu?.items.first)

        let group = try #require(world.appState.itemGroupManager.resolvedGroup(containing: alpha, in: ordered))
        guard case .user = group.origin else {
            Issue.record("the automatic cluster is stored before a foreign member joins")
            return
        }
        #expect(group.count == 3)
    }

    @Test("Adding to a stored group adds the item to that same group")
    func addToUserGroup() throws {
        let world = World()
        let alpha = World.item("Alpha")
        let beta = World.item("Beta")
        let gamma = World.item("Gamma")
        let ordered = [alpha, beta, gamma]
        let created = try #require(world.appState.itemGroupManager.createGroup(name: "Mine", items: [alpha, beta]))
        let built = try menu(.item(gamma), ordered, world)

        let addTo = try #require(entry(built, titled: String(localized: "Add to Group")))
        #expect(addTo.submenu?.items.map(\.title) == ["Mine"])
        try choose(addTo.submenu?.items.first)

        let stored = try #require(world.appState.itemGroupManager.groupSet.groups.first { $0.id == created.id })
        #expect(stored.memberIdentifiers.count == 3)
        #expect(world.appState.itemGroupManager.groupSet.groups.count == 1)
    }

    @Test("Removing a member leaves the rest of its group together")
    func removeMember() throws {
        let world = World()
        let items = ["Alpha", "Beta", "Gamma"].map(World.item)
        try #require(world.appState.itemGroupManager.createGroup(name: "Trio", items: items) != nil)
        let built = try menu(.item(items[0]), items, world)

        try choose(entry(built, titled: String(localized: "Remove “\(items[0].displayName)” from Group")))

        let manager = world.appState.itemGroupManager
        #expect(manager.resolvedGroup(containing: items[0], in: items) == nil)
        #expect(manager.resolvedGroup(containing: items[1], in: items)?.count == 2)
    }

    @Test("A group's menu offers Folder and Ungroup, and no Collapse or Expand, which drew nothing (#292)")
    func noCollapseEntry() throws {
        let world = World()
        let items = ["Alpha", "Beta"].map(World.item)
        try #require(world.appState.itemGroupManager.createGroup(name: "Duo", items: items) != nil)
        let group = try #require(world.appState.itemGroupManager.resolvedGroups(for: items).first)

        let built = try menu(.group(group), items, world)
        let titles = built.items.map(\.title)
        #expect(entry(built, titled: String(localized: "Show “Duo” as a Folder")) != nil)
        let offersCollapse = titles.contains { $0.hasPrefix("Collapse") || $0.hasPrefix("Expand") }
        #expect(!offersCollapse, "titles: \(titles)")
    }

    @Test("The Folder entry's help is the tooltip and is also what Accessibility reads (#317)")
    func folderEntryHelpReachesAccessibility() throws {
        let world = World()
        let items = ["Alpha", "Beta"].map(World.item)
        try #require(world.appState.itemGroupManager.createGroup(name: "Duo", items: items) != nil)
        let manager = world.appState.itemGroupManager
        let group = try #require(manager.resolvedGroups(for: items).first)

        let show = try #require(entry(menu(.group(group), items, world), titled: String(localized: "Show “Duo” as a Folder")))
        #expect(show.toolTip == GroupFolders.folderOffHelp, "the visible tooltip stays")
        #expect(show.accessibilityHelp() == GroupFolders.folderOffHelp, "and Accessibility reads it too")
    }

    @Test("Ungroup removes a stored group")
    func ungroupUserGroup() throws {
        let world = World()
        let items = ["Alpha", "Beta"].map(World.item)
        try #require(world.appState.itemGroupManager.createGroup(name: "Duo", items: items) != nil)
        let group = try #require(world.appState.itemGroupManager.resolvedGroups(for: items).first)

        try choose(entry(menu(.group(group), items, world), titled: String(localized: "Ungroup “Duo”")))

        #expect(world.appState.itemGroupManager.groupSet.groups.isEmpty)
        #expect(world.appState.itemGroupManager.resolvedGroups(for: items).isEmpty)
    }

    @Test("Ungrouping an app's automatic group keeps it from forming again")
    func ungroupAutomaticGroup() throws {
        let world = World()
        let pair = Self.pair()
        let group = try #require(world.appState.itemGroupManager.resolvedGroups(for: pair).first)
        let name = world.appState.itemGroupManager.displayName(for: group, in: pair, isScreened: { _ in false })

        try choose(entry(menu(.item(pair[1]), pair, world), titled: String(localized: "Ungroup “\(name)”")))

        #expect(world.appState.itemGroupManager.resolvedGroups(for: pair).isEmpty)
    }

    @Test("Ungroup on a folder says what turning it off does, as its tooltip and to Accessibility (#300)")
    func ungroupFolderHelp() throws {
        let world = World()
        let items = ["Alpha", "Beta"].map(World.item)
        let manager = world.appState.itemGroupManager
        let created = try #require(manager.createGroup(name: "Duo", items: items))
        let group = try #require(manager.resolvedGroups(for: items).first)
        let name = "Duo"
        let title = String(localized: "Ungroup “\(name)”")

        let plain = try #require(entry(menu(.group(group), items, world), titled: title))
        #expect(plain.toolTip == nil)
        world.appState.groupFolders.markFolder(created.id, true)
        let folder = try #require(entry(menu(.group(group), items, world), titled: title))
        #expect(folder.toolTip == GroupFolders.folderOffHelp)
        #expect(folder.accessibilityHelp() == GroupFolders.folderOffHelp)
    }
}
