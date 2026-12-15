//
//  RevealLockGroupEditTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Synchronization
import Testing
@testable import Thaw
import ThawUI

/// MB-SEC-056, wringer 02#2 and 06#1: screening changes what a group edit shows, never what it stores. A tile's menu, the
/// selection's grouping and Search's refusal copy name groups as their host may list them, take members from every item,
/// store no derived name, and refuse an edit that involves an item behind a lock for the host: no write, no undo step, no
/// name. Menus are built and chosen from with no window.
@MainActor
@Suite("Reveal lock: group edits write from every item and refuse for their host", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockGroupEditTests {
    /// An automatic cluster (two items of one app) and a loose item, all assigned to Hidden. The inert controller lists
    /// them where they are seated, and the saved record puts them behind Hidden's lock.
    private static let pair1 = RevealLockListsWorld.item(app: "Pair", "Pair1")
    private static let pair2 = RevealLockListsWorld.item(app: "Pair", "Pair2")
    private static let loose = RevealLockListsWorld.item(app: "Loose", "Loose")

    /// Pal0 and Sol0, assigned to Hidden in the saved record and listed nowhere, put Pal2 and Sol1, unassigned and drawn in
    /// Visible, behind Hidden's lock; Pal1 and Pal3, assigned to Visible, stay listed in Pal's cluster.
    private static let pal0 = RevealLockListsWorld.item(app: "Pal", "Pal0")
    private static let pal1 = RevealLockListsWorld.item(app: "Pal", "Pal1")
    private static let pal2 = RevealLockListsWorld.item(app: "Pal", "Pal2")
    private static let pal3 = RevealLockListsWorld.item(app: "Pal", "Pal3")
    private static let sol0 = RevealLockListsWorld.item(app: "Sol", "Sol0")
    private static let sol1 = RevealLockListsWorld.item(app: "Sol", "Sol1")
    private static let other = RevealLockListsWorld.item(app: "Other", "Other")

    private static let refusal = LayoutGroupEditScreen.refusal()

    private func bar(_ section: MenuBarSectionName, in lists: RevealLockListsWorld, host: UUID?) throws -> (LayoutBarScrollView, LayoutBarContainer) {
        let selection = LayoutSelectionModel { _ in }
        selection.presentationID = host
        let scrollView = LayoutBarScrollView(appState: lists.appState, section: section, selection: selection)
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
        let container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        container.rebuildViews()
        return (scrollView, container)
    }

    /// The tile menu of item, as a right-click on its tile builds it.
    private func tileMenu(_ item: MenuBarItem, in container: LayoutBarContainer, _ lists: RevealLockListsWorld) throws -> NSMenu {
        try #require(LayoutBarItemMenu.menu(
            subject: .item(item),
            section: container.section,
            orderedItems: container.groupEditItems,
            appState: lists.appState,
            presentationID: container.presentationID
        ))
    }

    private func submenu(_ menu: NSMenu, _ title: String) -> [NSMenuItem] {
        menu.items.first { $0.title == title }?.submenu?.items ?? []
    }

    private func choose(_ entry: NSMenuItem?) throws {
        let entry = try #require(entry as? ClosureMenuItem)
        _ = entry.target?.perform(entry.action)
    }

    @Test("In a host unlocked on its own, a tile menu's add to an automatic cluster stores every member and no name, so a relock screens the name shown")
    func unlockedHostAddStoresFullMembershipAndNoName() async throws {
        let lists = try RevealLockListsWorld()
        lists.world.seat([Self.pair1, Self.pair2, Self.loose], in: .visible)
        lists.assign([Self.pair1.uniqueIdentifier: .hidden, Self.pair2.uniqueIdentifier: .hidden, Self.loose.uniqueIdentifier: .hidden])
        let host = UUID()
        lists.gate.presentationOpened(host)
        let (scrollView, container) = try bar(.visible, in: lists, host: host)
        let manager = lists.appState.itemGroupManager
        let ordered = container.groupEditItems
        let cluster = try #require(manager.resolvedGroup(containing: Self.pair1, in: ordered))
        let mainsName = manager.displayName(for: cluster, in: ordered) { _ in false }
        let counted = String(localized: "\(2) items")
        #expect(mainsName != counted, "the cluster is named after its app with nothing screened")

        // Locked for the host: the menu calls the cluster by its size.
        #expect(try submenu(tileMenu(Self.loose, in: container, lists), String(localized: "Add to Group")).map(\.title) == [counted])

        await LayoutBarLockedPlaceholder.unlock([.hidden], gate: lists.gate, presentationID: host, remote: nil)
        try #require(lists.gate.lockedSections(for: host).isEmpty && lists.gate.isScreened(Self.pair1.uniqueIdentifier))
        let entries = try submenu(tileMenu(Self.loose, in: container, lists), String(localized: "Add to Group"))
        #expect(entries.map(\.title) == [mainsName], "unlocked, the host names it as main does")
        try choose(entries.first)

        let stored = try #require(manager.resolvedGroup(containing: Self.loose, in: ordered))
        guard case let .user(id) = stored.origin else {
            Issue.record("the cluster was stored as a group")
            return
        }
        #expect(stored.count == 3, "every member, screened elsewhere or not")
        #expect(manager.groupSet.group(id: id)?.name == nil, "no derived name is stored (N1): it's derived where shown")
        let screen = LayoutGroupEditScreen(appState: lists.appState, presentationID: host)
        #expect(manager.displayName(for: stored, in: ordered, isScreened: screen.isScreened) == mainsName, "still unlocked for the host")

        lists.gate.relockAndHide(because: "a test relocks")
        try #require(lists.gate.isScreened(Self.pair1.uniqueIdentifier, for: host))
        #expect(
            manager.displayName(for: stored, in: ordered, isScreened: screen.isScreened) == String(localized: "\(3) items"),
            "relocked, the host names the group by its size, never by a locked member's app"
        )
        withExtendedLifetime(scrollView) {}
    }

    @Test("Where a member is locked for the host, adding, grouping, a folder, ungrouping and removing are refused, and nothing is written")
    func lockedMemberRefusesEveryGroupEdit() throws {
        let lists = try RevealLockListsWorld()
        lists.world.seat([Self.pal1, Self.pal2, Self.pal3, Self.other, Self.sol1], in: .visible)
        lists.assign([:])
        let announced = Mutex([String]())
        lists.appState.layoutFeedback.announce = { text, _ in announced.withLock { $0.append(text) } }
        let manager = lists.appState.itemGroupManager
        let undo = lists.appState.layoutUndo
        let (scrollView, container) = try bar(.visible, in: lists, host: nil)

        // Built while nothing is screened, so Sol1 is still offered as a partner, and chosen after the move behind the lock.
        let otherMenu = try tileMenu(Self.other, in: container, lists)
        let selection = LayoutSelectionModel { _ in }
        selection.update(container.groupEditItems.map { LayoutSelection.Unit(memberIDs: [$0.uniqueIdentifier], isSelectable: true) }, in: .visible)
        selection.click(Self.other.uniqueIdentifier, in: .visible, kind: .replace)
        selection.click(Self.sol1.uniqueIdentifier, in: .visible, kind: .toggle)
        let pair = try #require(LayoutSelectionGrouping.make(selection: selection, appState: lists.appState))

        lists.assign([
            Self.pal0.uniqueIdentifier: .hidden, Self.pal1.uniqueIdentifier: .visible, Self.pal3.uniqueIdentifier: .visible,
            Self.sol0.uniqueIdentifier: .hidden,
        ])
        try #require(lists.gate.isScreened(Self.pal2.uniqueIdentifier) && lists.gate.isScreened(Self.sol1.uniqueIdentifier))
        try #require(!lists.gate.isScreened(Self.pal1.uniqueIdentifier) && !lists.gate.isScreened(Self.other.uniqueIdentifier))
        container.rebuildViews()
        let before = manager.snapshot()
        var refusals = 0
        func expectRefused(_ what: Comment, _ edit: () throws -> Void) rethrows {
            try edit()
            refusals += 1
            #expect(announced.withLock { $0.count } == refusals, what)
            #expect(manager.snapshot() == before && !undo.canUndo, what)
        }

        try expectRefused("Group With a partner that went behind the lock") {
            try choose(submenu(otherMenu, String(localized: "Group With")).first { $0.title == Self.sol1.displayName })
        }
        try expectRefused("Add to Pal's cluster, which holds a member behind the lock") {
            try choose(submenu(tileMenu(Self.other, in: container, lists), String(localized: "Add to Group")).first)
        }
        let palMenu = try tileMenu(Self.pal1, in: container, lists)
        let clusterName = palMenu.items.first { $0.title.hasPrefix("Ungroup “") }?.title
        try expectRefused("Show as a Folder") {
            try choose(palMenu.items.first { $0.title.hasPrefix("Show “") })
        }
        try expectRefused("Ungroup") {
            try choose(palMenu.items.first { $0.title == clusterName })
        }
        try expectRefused("Remove from Group") {
            try choose(palMenu.items.first { $0.title == String(localized: "Remove “\(Self.pal1.displayName)” from Group") })
        }
        expectRefused("the selection's Group") {
            #expect(pair.group() == nil)
        }
        selection.click(Self.other.uniqueIdentifier, in: .visible, kind: .replace)
        let joining = try #require(LayoutSelectionGrouping.make(selection: selection, appState: lists.appState))
        let palCluster = try #require(joining.joinableGroups.first)
        expectRefused("the selection's Add to Group") {
            joining.add(to: palCluster)
        }
        // Exactly Pal's cluster, so Make Folder goes straight to the folder.
        for (index, pal) in [Self.pal1, Self.pal2, Self.pal3].enumerated() {
            selection.click(pal.uniqueIdentifier, in: .visible, kind: index == 0 ? .replace : .toggle)
        }
        expectRefused("the selection's Make Folder") {
            LayoutSelectionGrouping.make(selection: selection, appState: lists.appState)?.makeFolder(folders: lists.appState.groupFolders)
        }

        let refusal = "\(Self.refusal.title). \(Self.refusal.message)"
        #expect(announced.withLock { $0.allSatisfy { $0 == refusal } }, "every refusal is the one that names no item")
        for name in ["Pal", "Sol", "Other"] {
            #expect(!refusal.contains(name))
        }
        withExtendedLifetime(scrollView) {}
    }

    @Test("Search's refusal copy names a group as the lock lets it be named")
    func searchRefusalGroupNameIsScreened() throws {
        let lists = try RevealLockListsWorld()
        let ordered = [Self.pair1, Self.pair2, Self.loose]
        lists.assign([Self.pair1.uniqueIdentifier: .hidden, Self.pair2.uniqueIdentifier: .hidden])
        let screened = MenuBarSearchItemActions.groupDisplayName(for: [Self.pair1, Self.pair2], in: ordered, appState: lists.appState)
        #expect(screened == String(localized: "\(2) items"), "both members are behind the lock")

        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let cluster = try #require(lists.appState.itemGroupManager.resolvedGroup(containing: Self.pair1, in: ordered))
        let open = MenuBarSearchItemActions.groupDisplayName(for: [Self.pair1, Self.pair2], in: ordered, appState: lists.appState)
        #expect(open == lists.appState.itemGroupManager.displayName(for: cluster, in: ordered) { _ in false })
        #expect(open != screened)
    }
}
