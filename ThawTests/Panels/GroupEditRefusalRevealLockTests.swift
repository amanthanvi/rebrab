//
//  GroupEditRefusalRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

/// MB-SEC-056, #489's N2 and N3: a group edit refused from Search shows Search's HUD while Search is up, as its other
/// refusals do, and a tile menu disables the group entries that can only be refused, though one chosen after a relock is
/// still refused; so does the selection menu (#502). The HUD shows in a slot of the test's own, through the off-desktop
/// presenter; no menu is shown.
@MainActor
@Suite("Reveal lock: group edit refusals", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct GroupEditRefusalRevealLockTests {
    @MainActor
    final class Heard {
        var texts: [String] = []
    }

    private static let palHidden = RevealLockListsWorld.item(app: "Pal", "PalHidden")
    private static let palLoose = RevealLockListsWorld.item(app: "Pal", "PalLoose")
    private static let sol = RevealLockListsWorld.item(app: "Sol", "Sol")
    private static let loose = RevealLockListsWorld.item(app: "Loose", "Loose")

    @Test("Search's group edit refusal shows its HUD while Search is up, and Layout's notice otherwise")
    func searchRefusalShowsTheHUD() throws {
        let lists = try RevealLockListsWorld()
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden])
        let screen = LayoutGroupEditScreen(appState: lists.appState, presentationID: nil)
        let heard = Heard()
        let announce = RebrabHUD.announce
        RebrabHUD.announce = { heard.texts.append($0) }
        defer { RebrabHUD.announce = announce }

        lists.appState.navigationState.isSearchPresented = true
        defer { lists.appState.navigationState.isSearchPresented = false }
        RebrabHUD.$slotForTesting.withValue(RebrabHUD.Slot()) {
            #expect(!screen.admits([Self.palHidden]))
            RebrabHUD.dismiss()
        }
        #expect(heard.texts == [LayoutGroupEditScreen.refusal().title])
        #expect(lists.appState.layoutFeedback.refusal == nil)

        lists.appState.navigationState.isSearchPresented = false
        #expect(!screen.admits([Self.palHidden]))
        #expect(lists.appState.layoutFeedback.refusal?.title == LayoutGroupEditScreen.refusal().title)
        #expect(heard.texts.count == 1)
    }

    /// Sol's tile menu in Visible, Sol grouped with Pal's loose item, which Hidden's lock covers by its app.
    private func menu(_ lists: RevealLockListsWorld) throws -> NSMenu {
        try #require(LayoutBarItemMenu.menu(
            subject: .item(Self.sol), section: .visible, orderedItems: [Self.sol, Self.palLoose], appState: lists.appState
        ))
    }

    /// The member and group entries: Remove, Show as a Folder and Ungroup; and a loose item's Add to Group targets.
    private func entries(_ menu: NSMenu, _ lists: RevealLockListsWorld) throws -> [NSMenuItem] {
        let loose = try #require(LayoutBarItemMenu.menu(
            subject: .item(Self.loose), section: .visible, orderedItems: [Self.sol, Self.palLoose, Self.loose], appState: lists.appState
        )?.items.first { $0.title == "Add to Group" }?.submenu?.items)
        return menu.items.filter { $0.title.hasPrefix("Remove ") || $0.title.hasSuffix("as a Folder") || $0.title.hasPrefix("Ungroup ") } + loose
    }

    /// Whether AppKit draws entry enabled: its target's validation, not isEnabled.
    private func drawnEnabled(_ entry: NSMenuItem) -> Bool? {
        (entry.target as? NSMenuItemValidation)?.validateMenuItem(entry)
    }

    @Test("A tile menu disables the group entries a lock can only refuse; one chosen after a relock is still refused")
    func lockedEntriesAreDisabled() throws {
        let lists = try RevealLockListsWorld()
        lists.name([Self.palLoose, Self.sol, Self.loose])
        lists.world.seat([Self.sol, Self.palLoose, Self.loose], in: .visible)
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden, Self.sol.uniqueIdentifier: .visible, Self.loose.uniqueIdentifier: .visible])
        let manager = lists.appState.itemGroupManager
        try #require(manager.createGroup(name: nil, items: [Self.sol, Self.palLoose]) != nil)

        let locked = try entries(menu(lists), lists)
        #expect(locked.count == 4 && locked.allSatisfy { !$0.isEnabled && drawnEnabled($0) == false }, "\(locked.map { ($0.title, $0.isEnabled) })")

        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let open = try entries(menu(lists), lists)
        #expect(open.count == 4 && open.allSatisfy { $0.isEnabled && drawnEnabled($0) == true })

        lists.gate.relockAndHide(because: "a test relocks")
        let ungroup = try #require(open.first { $0.title.hasPrefix("Ungroup ") } as? ClosureMenuItem)
        _ = ungroup.target?.perform(ungroup.action)
        #expect(manager.groupSet.groups.count == 1, "still refused when chosen")
        #expect(lists.appState.layoutFeedback.refusal?.title == LayoutGroupEditScreen.refusal().title)
    }

    /// The selection menu's grouping entries for items in Visible: Group N Items, Make Folder and Add to Group's targets.
    private func selectionEntries(_ items: [MenuBarItem], _ lists: RevealLockListsWorld) -> (group: NSMenuItem?, folder: NSMenuItem?, targets: [NSMenuItem]) {
        let grouping = LayoutSelectionGrouping(
            items: items, sectionItems: [Self.sol, Self.palLoose, Self.loose], manager: lists.appState.itemGroupManager,
            undoManager: lists.appState.layoutUndo, folders: lists.appState.groupFolders,
            screen: LayoutGroupEditScreen(appState: lists.appState, presentationID: nil)
        )
        let menu = NSMenu()
        LayoutSelectionActions(selection: LayoutSelectionModel(), appState: lists.appState).addGroupingEntries(to: menu, grouping: grouping)
        let targets = menu.items.first { $0.title == "Add to Group" }?.submenu?.items ?? []
        return (menu.items.first { $0.title.hasPrefix("Group ") }, menu.items.first { $0.title == "Make Folder" }, targets)
    }

    /// Sol, Loose and Pal's loose item seated in Visible, with Pal's other item in the locked Hidden.
    private func selectionWorld() throws -> RevealLockListsWorld {
        let lists = try RevealLockListsWorld()
        lists.name([Self.palLoose, Self.sol, Self.loose])
        lists.world.seat([Self.sol, Self.palLoose, Self.loose], in: .visible)
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden, Self.sol.uniqueIdentifier: .visible, Self.loose.uniqueIdentifier: .visible])
        return lists
    }

    @Test("The selection menu draws Group and Make Folder disabled for a selection that already is a group or a folder (#502)")
    func selectionMenuGroupEntry() throws {
        let lists = try selectionWorld()
        let fresh = try #require(selectionEntries([Self.sol, Self.loose], lists).group)
        #expect(fresh.isEnabled && drawnEnabled(fresh) == true)

        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.sol, Self.loose]))
        let grouped = selectionEntries([Self.sol, Self.loose], lists)
        #expect(grouped.group.flatMap(drawnEnabled) == false, "the selection already is a group")
        #expect(grouped.folder.flatMap(drawnEnabled) == true)

        // In the preview run the folder's icon goes on OwnStatusBar's stand-in bar, which is never on screen.
        lists.appState.groupFolders.markFolder(group.id, true)
        let folder = try #require(selectionEntries([Self.sol, Self.loose], lists).folder)
        #expect(drawnEnabled(folder) == false && folder.state == .on, "the selection already is a folder")
    }

    @Test("The selection menu disables Group, Make Folder and Add to Group's targets a lock can only refuse (#502)")
    func selectionMenuLockedEntries() throws {
        let lists = try selectionWorld()
        try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.sol, Self.loose]) != nil)

        let locked = selectionEntries([Self.palLoose, Self.loose], lists)
        let lockedEntries = [locked.group, locked.folder].compactMap(\.self) + locked.targets
        #expect(lockedEntries.count == 3 && lockedEntries.allSatisfy { drawnEnabled($0) == false }, "\(lockedEntries.map { ($0.title, drawnEnabled($0)) })")

        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let open = selectionEntries([Self.palLoose, Self.loose], lists)
        let openEntries = [open.group, open.folder].compactMap(\.self) + open.targets
        #expect(openEntries.count == 3 && openEntries.allSatisfy { drawnEnabled($0) == true }, "\(openEntries.map { ($0.title, drawnEnabled($0)) })")
    }
}
