//
//  FolderDissolveTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #300: an edit that would drop a folder's group puts the folder's members back first, by #291's rule and under one
/// authorization, then makes the edit. Members the edit takes out stay; the ones left behind go back. A cancel, a swap,
/// or groups changed while Touch ID is up change nothing. Unless a test says otherwise, a member was in Visible before.
@MainActor
@Suite("Folder dissolve", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct FolderDissolveTests {
    private typealias World = FolderRestoreWorld

    private static let alpha = World.item("Alpha", "A")
    private static let gamma = World.item("Gamma", "C")

    /// Alpha and Gamma, both from Visible, in a folder.
    private func folder(_ world: World, _ items: [MenuBarItem] = [alpha, gamma], before: MenuBarSectionName = .visible) throws -> UUID {
        for item in items {
            world.place(before, item)
        }
        let id = try world.group(items)
        world.folder(id, true)
        for item in items {
            try #require(world.section(item) == .hidden)
        }
        return id
    }

    /// Ungroup as Settings and Layout run it. No undo group around it: its registration opens its own, so a cancel leaves
    /// no empty step behind.
    private func ungroup(_ world: World, _ id: UUID) {
        UngroupUndo.ungroup(.user(id), name: "Duo", manager: world.groups, undoManager: world.undoManager)
    }

    /// Layout's group edit, as its menus make it.
    private func edit(_ world: World, taking: Set<String> = [], _ edit: @escaping GroupEdit) {
        LayoutEditUndo.editGroups("Edit", manager: world.groups, undoManager: world.undoManager, taking: taking, edit: edit)
    }

    private func grouping(_ world: World, _ items: [MenuBarItem], in section: [MenuBarItem]) -> LayoutSelectionGrouping {
        LayoutSelectionGrouping(items: items, sectionItems: section, manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
    }

    // MARK: Ungroup (D1)

    @Test("Ungroup puts the members back under one Touch ID, and the flag, the notes and the group go")
    func ungroupPutsMembersBack() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha)
        world.place(.alwaysHidden, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        world.folder(id, true)
        try #require(world.section(Self.gamma) == .hidden)
        try world.lock(answering: [.granted])

        ungroup(world, id)
        await world.settle { !world.isFolder(id) }
        #expect(world.script.asked == 1)
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.gamma) == .alwaysHidden)
        #expect(!world.isFolder(id))
        #expect(world.groups.groupSet.group(id: id) == nil)
        #expect(world.notes(id) == nil)
        #expect(world.undoManager.canUndo)
    }

    @Test("Ungroup with Hidden locked and Touch ID dismissed changes nothing and leaves nothing to undo")
    func ungroupCancelKeepsTheFolder() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)
        let notes = try #require(world.notes(id))
        let groups = world.groups.snapshot()
        try world.lock(answering: [.dismissed])

        ungroup(world, id)
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(id))
        #expect(world.notes(id) == notes)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .hidden)
        #expect(!world.undoManager.canUndo)
    }

    @Test("Ungroup leaves a member that was in Hidden before the folder in Hidden")
    func ungroupHiddenStaysHidden() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha)
        world.place(.hidden, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        world.folder(id, true)

        ungroup(world, id)
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.gamma) == .hidden)
        #expect(!world.isFolder(id))
    }

    @Test("A folder made before notes were kept: Ungroup puts its running Hidden members in Visible")
    func legacyFolderUngroup() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)
        world.folders.restoreFolder(id, priorSections: nil)

        ungroup(world, id)
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.gamma) == .visible)
    }

    @Test("Under Per-app an app's quit member follows its running one through Ungroup", arguments: [true, false])
    func perAppCarries(perApp: Bool) throws {
        let world = try World()
        let xray = World.item("Xray", "X1"), quit = World.item("Xray", "X3"), bravo = World.item("Bravo", "B")
        world.run([xray, quit, bravo])
        world.place(.visible, xray)
        world.place(.hidden, quit, bravo)
        let id = try world.group([xray, quit, bravo])
        world.folder(id, true)

        world.run([xray, bravo])
        GroupFolders.$perAppForTesting.withValue(perApp) {
            ungroup(world, id)
        }
        #expect(world.section(xray) == .visible)
        #expect(world.section(quit) == (perApp ? .visible : .hidden))
        #expect(world.section(bravo) == .hidden)
    }

    @Test("An ordinary group's Ungroup, removal and steal run at once, ask nothing and move nothing")
    func ordinaryGroupUnaffected() async throws {
        let world = try World()
        let bravo = World.item("Bravo", "B"), delta = World.item("Delta", "D")
        world.run([Self.alpha, Self.gamma, bravo, delta])
        world.place(.hidden, Self.alpha, Self.gamma, bravo, delta)
        let duo = try world.group([Self.alpha, Self.gamma])
        let pair = try world.group([bravo, delta])
        try world.lock(answering: [.dismissed])

        ungroup(world, duo)
        #expect(world.groups.groupSet.group(id: duo) == nil)
        edit(world, taking: [bravo.uniqueIdentifier]) { $0.removeMember(bravo) }
        #expect(world.groups.groupSet.group(id: pair) == nil)
        edit(world) { _ = $0.createGroup(name: nil, items: [Self.alpha, delta]) }
        await world.settle()
        #expect(world.groups.groupSet.groups.count == 1)
        #expect(world.script.asked == 0)
        for item in [Self.alpha, Self.gamma, bravo, delta] {
            #expect(world.section(item) == .hidden)
        }
    }

    // MARK: Removal (D2)

    @Test("Layout's Remove from Group on a folder of two: the one left goes back, the removed one stays in Hidden")
    func removeLeavesTheRemovedPut() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)

        edit(world, taking: [Self.gamma.uniqueIdentifier]) { $0.removeMember(Self.gamma) }
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.gamma) == .hidden)
        #expect(!world.isFolder(id))
        #expect(world.groups.groupSet.group(id: id) == nil)
    }

    @Test("Settings' minus on a member that isn't running: the one left goes back; the removed one stays, by identifier")
    func removeFromSettingsNotRunning() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)
        world.run([Self.alpha])

        let identifier = Self.gamma.uniqueIdentifier
        world.groups.routing({ $0.removeMemberIdentifier(identifier) }, taking: [identifier])
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.gamma) == .hidden)
        #expect(!world.isFolder(id))
    }

    @Test("A removal that leaves two members keeps the folder on, and nothing moves or asks")
    func removeKeepsFolderWhenTwoRemain() async throws {
        let world = try World()
        let bravo = World.item("Bravo", "B")
        world.run([Self.alpha, bravo, Self.gamma])
        let id = try folder(world, [Self.alpha, bravo, Self.gamma])
        try world.lock(answering: [.dismissed])

        edit(world, taking: [Self.gamma.uniqueIdentifier]) { $0.removeMember(Self.gamma) }
        await world.settle()
        #expect(world.isFolder(id))
        #expect(world.groups.groupSet.group(id: id)?.memberIdentifiers.count == 2)
        #expect(world.script.asked == 0)
        for item in [Self.alpha, bravo, Self.gamma] {
            #expect(world.section(item) == .hidden)
        }
    }

    // MARK: Taken into another group (D3)

    @Test("Group With takes a folder's member: the one left goes back, the taken one stays, and the user is told")
    func groupWithDissolves() throws {
        let world = try World()
        let xray = World.item("Xray", "X")
        world.run([Self.alpha, Self.gamma, xray])
        let id = try folder(world)
        world.place(.hidden, xray)
        let name = try world.folders.folderName(for: #require(world.groups.groupSet.group(id: id)))

        edit(world) { _ = $0.createGroup(name: nil, items: [Self.alpha, xray]) }
        #expect(world.section(Self.gamma) == .visible)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(!world.isFolder(id))
        #expect(world.groups.groupSet.group(containing: Self.alpha.uniqueIdentifier)?.memberIdentifiers.count == 2)
        #expect(world.appState.layoutFeedback.refusal?.title == GroupFolders.noLongerFolder(name).title)
    }

    @Test("Group Items that dissolves two folders asks once and puts both back")
    func groupItemsTwoFoldersOneAsk() async throws {
        let world = try World()
        let bravo = World.item("Bravo", "B"), delta = World.item("Delta", "D")
        world.run([Self.alpha, bravo, Self.gamma, delta])
        let first = try folder(world, [Self.alpha, bravo])
        let second = try folder(world, [Self.gamma, delta])
        try world.lock(answering: [.granted])

        grouping(world, [Self.alpha, Self.gamma], in: [Self.alpha, bravo, Self.gamma, delta]).group()
        await world.settle { !world.isFolder(first) && !world.isFolder(second) }
        #expect(world.script.asked == 1)
        #expect(world.section(bravo) == .visible)
        #expect(world.section(delta) == .visible)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .hidden)
        #expect(world.groups.groupSet.groups.count == 1)
    }

    @Test("Group Items over two folders, Touch ID dismissed: neither changes")
    func groupItemsTwoFoldersCancel() async throws {
        let world = try World()
        let bravo = World.item("Bravo", "B"), delta = World.item("Delta", "D")
        world.run([Self.alpha, bravo, Self.gamma, delta])
        let first = try folder(world, [Self.alpha, bravo])
        let second = try folder(world, [Self.gamma, delta])
        let groups = world.groups.snapshot()
        try world.lock(answering: [.dismissed])

        grouping(world, [Self.alpha, Self.gamma], in: [Self.alpha, bravo, Self.gamma, delta]).group()
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(first) && world.isFolder(second))
        #expect(world.section(bravo) == .hidden)
        #expect(world.section(delta) == .hidden)
    }

    @Test("Add to a folder takes a member out of another: the taken one ends in the target's section with its app's items")
    func addToTakesFromFolder() throws {
        let world = try World()
        let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2"), bravo = World.item("Bravo", "B")
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        world.run([apple, bravo, xray, yankee])
        let source = try folder(world, [apple, bravo])
        let target = try folder(world, [xray, yankee])
        world.run([apple, appleTwo, bravo, xray, yankee])
        world.place(.visible, appleTwo)

        let section = [apple, bravo, xray, yankee]
        let joining = grouping(world, [apple], in: section)
        let resolved = try #require(joining.joinableGroups.first { $0.origin == .user(target) })
        joining.add(to: resolved)
        #expect(!world.isFolder(source))
        #expect(world.section(bravo) == .visible, "left behind, back where it was")
        #expect(world.section(apple) == .hidden, "taken, it stays in the section of the folder it joined")
        #expect(world.groups.groupSet.group(id: target)?.contains(appleTwo.uniqueIdentifier) == true)
        #expect(world.section(appleTwo) == .hidden, "its app's item followed it, once the add had landed")
    }

    @Test("Add to a folder that takes a member out of another, Touch ID dismissed: nothing changes, its app's items included")
    func addToCancelChangesNothing() async throws {
        let world = try World()
        let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2"), bravo = World.item("Bravo", "B")
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        world.run([apple, bravo, xray, yankee])
        let source = try folder(world, [apple, bravo])
        let target = try folder(world, [xray, yankee])
        world.run([apple, appleTwo, bravo, xray, yankee])
        world.place(.visible, appleTwo)
        let groups = world.groups.snapshot()
        try world.lock(answering: [.dismissed, .dismissed])

        let joining = grouping(world, [apple], in: [apple, bravo, xray, yankee])
        let resolved = try #require(joining.joinableGroups.first { $0.origin == .user(target) })
        joining.add(to: resolved)
        await world.settle { world.script.asked >= 1 }
        await world.settle()
        #expect(world.script.asked == 1)
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(source))
        #expect(world.section(bravo) == .hidden)
        #expect(world.section(appleTwo) == .visible, "the app's item moves only once the add has landed")
    }

    @Test("Add to after Touch ID is one undo step: its app item's move and the groups undo together, the other folder made one again")
    func addToUnderLockOneUndoStep() async throws {
        let world = try World()
        let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2"), bravo = World.item("Bravo", "B")
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        world.run([apple, bravo, xray, yankee])
        let source = try folder(world, [apple, bravo])
        let target = try folder(world, [xray, yankee])
        world.run([apple, appleTwo, bravo, xray, yankee])
        world.place(.visible, appleTwo)
        let groups = world.groups.snapshot()
        try world.lock(answering: [.granted, .granted, .granted])

        let joining = grouping(world, [apple], in: [apple, bravo, xray, yankee])
        let resolved = try #require(joining.joinableGroups.first { $0.origin == .user(target) })
        joining.add(to: resolved)
        await world.settle { world.section(appleTwo) == .hidden }
        try #require(!world.isFolder(source))
        try #require(world.section(bravo) == .visible)

        world.undoManager.undo()
        await world.settle { world.isFolder(source) && world.section(appleTwo) == .visible }
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(source))
        #expect(world.section(appleTwo) == .visible)
        #expect(world.section(bravo) == .hidden)
        #expect(!world.undoManager.canUndo, "the add, the folder's restore and the app item's move were one step")
    }

    @Test("Folder on takes an app's item out of another folder, which puts its other member back first")
    func folderOnTakesSiblingFromFolder() throws {
        let world = try World()
        let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2"), bravo = World.item("Bravo", "B")
        let zulu = World.item("Zulu", "Z")
        world.run([apple, bravo, zulu])
        let source = try folder(world, [apple, bravo])
        world.run([apple, appleTwo, bravo, zulu])
        world.place(.visible, appleTwo, zulu)
        let target = try world.group([appleTwo, zulu])

        world.folder(target, true)
        #expect(!world.isFolder(source))
        #expect(world.isFolder(target))
        #expect(world.section(bravo) == .visible)
        #expect(world.section(apple) == .hidden)
        #expect(world.groups.groupSet.group(id: target)?.contains(apple.uniqueIdentifier) == true)
    }

    @Test("Naming an app's automatic group takes its item out of a folder, which puts its other member back first")
    func nameAutomaticDissolves() throws {
        let world = try World()
        let auto = World.item("Auto", "U1"), autoTwo = World.item("Auto", "U2"), bravo = World.item("Bravo", "B")
        world.run([auto, bravo])
        let id = try folder(world, [auto, bravo])
        world.run([auto, autoTwo, bravo])
        world.place(.hidden, autoTwo)

        edit(world) { $0.rename(.automatic(auto.tag.namespace), to: "Auto group", members: [auto, autoTwo]) }
        #expect(!world.isFolder(id))
        #expect(world.section(bravo) == .visible)
        #expect(world.section(auto) == .hidden)
        #expect(world.groups.groupSet.group(containing: auto.uniqueIdentifier)?.name == "Auto group")
    }

    @Test("A kept member whose join didn't happen goes back with the rest")
    func joinFailedKeptMemberGoesBack() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)

        var outcome: GroupFolders.EditOutcome?
        world.folders.dissolving([id], keeping: [Self.alpha.canonicalIdentifier], change: { $0.ungroup(.user(id)) }) { outcome = $0 }
        #expect(outcome != nil && outcome != .refused && outcome != .cancelled)
        #expect(world.section(Self.gamma) == .visible)
        #expect(world.section(Self.alpha) == .visible, "it joined nothing, so it goes back by the same rule")
    }

    @Test("Make Folder that takes a folder's member, with Hidden locked: one Touch ID, one folder, one undo step")
    func makeFolderUnderLock() async throws {
        let world = try World()
        let xray = World.item("Xray", "X")
        world.run([Self.alpha, Self.gamma, xray])
        let old = try folder(world)
        world.place(.hidden, xray)
        try world.lock(answering: [.granted])

        grouping(world, [Self.alpha, xray], in: [Self.alpha, Self.gamma, xray]).makeFolder(folders: world.folders)
        let made = { world.groups.groupSet.group(containing: xray.uniqueIdentifier)?.id }
        await world.settle { made().map(world.isFolder) == true }
        #expect(world.script.asked == 1)
        #expect(!world.isFolder(old))
        #expect(made().map(world.isFolder) == true)
        #expect(world.section(Self.gamma) == .visible)
        #expect(world.undoManager.undoActionName == String(localized: "Make Folder"))
    }

    @Test("A drop on a group that takes a folder's member waits for Touch ID, then says it was added")
    func groupDropPending() async throws {
        let world = try World()
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        world.run([Self.alpha, Self.gamma, xray, yankee])
        _ = try folder(world)
        world.place(.hidden, xray, yankee)
        let target = try world.group([xray, yankee])
        let group = try #require(world.groups.groupSet.group(id: target))
        try world.lock(answering: [.granted])

        var later: LayoutGroupNavigation.AddOutcome?
        let now = LayoutGroupNavigation.add(
            [Self.alpha.uniqueIdentifier], to: group, manager: world.groups, undoManager: world.undoManager, folders: world.folders,
            sectionItems: { $0 == .hidden ? [Self.alpha, Self.gamma, xray, yankee] : [] }
        ) { later = $0 }
        #expect(now == .pending)
        await world.settle { later != nil }
        #expect(later == .added)
        #expect(world.groups.groupSet.group(id: target)?.contains(Self.alpha.uniqueIdentifier) == true)
    }

    // MARK: While Touch ID is up

    @Test("A profile apply while Touch ID is up: the dissolve writes nothing and says why")
    func profileApplyWhileAsking() async throws {
        let world = try World()
        let bravo = World.item("Bravo", "B"), delta = World.item("Delta", "D")
        world.run([Self.alpha, Self.gamma, bravo, delta])
        let id = try folder(world)
        try world.lock(answering: [.granted])

        ungroup(world, id)
        var profile = world.groups.snapshot()
        _ = profile.createGroup(name: nil, memberIdentifiers: [bravo.uniqueIdentifier, delta.uniqueIdentifier])
        world.groups.apply(profile)
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.isFolder(id))
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.groups.snapshot() == profile)
        #expect(world.appState.layoutFeedback.refusal?.title == GroupFolders.groupsChangedRefusal.title)
        #expect(!world.undoManager.canUndo)
    }

    @Test("A second Ungroup or a Folder off while Touch ID is up joins the first: one prompt, and both finish", arguments: [true, false])
    func secondRequestJoinsTheWait(viaFolderOff: Bool) async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)
        try world.lock(answering: [.granted, .granted])

        ungroup(world, id)
        if viaFolderOff {
            world.folder(id, false)
        } else {
            ungroup(world, id)
        }
        await world.settle { world.groups.groupSet.group(id: id) == nil }
        await world.settle()
        #expect(world.script.asked == 1)
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.gamma) == .visible)
        #expect(world.appState.layoutFeedback.refusal == nil, "the second request finished with the first, not refused for groups that changed")
    }

    @Test("Joined requests are dropped together when Touch ID is dismissed")
    func joinedRequestsDropTogether() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)
        let groups = world.groups.snapshot()
        try world.lock(answering: [.dismissed, .dismissed])

        ungroup(world, id)
        world.folder(id, false)
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.script.asked == 1)
        #expect(world.isFolder(id))
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(Self.alpha) == .hidden)
    }

    @Test("A swap begun while Touch ID is up: the dissolve writes nothing")
    func swapBeginsWhileAsking() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)
        try world.lock(answering: [.granted])
        defer { SwapMemory.clear() }

        ungroup(world, id)
        SwapMemory(sectionsBefore: [:], sectionsSwapped: [:], orderBefore: [:]).save()
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.isFolder(id))
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.groups.groupSet.group(id: id) != nil)
    }

    @Test("A layout reset while Touch ID is up: the moves are worked out again at the grant, from the reset's notes")
    func movesRecomputedAtGrant() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)
        try world.lock(answering: [.granted])

        ungroup(world, id)
        // A reset isn't gated and names every section, so the folder's notes become where its members are now.
        world.appState.itemManager.resetControllerAssignment(
            to: [Self.alpha.canonicalIdentifier: .hidden, Self.gamma.canonicalIdentifier: .alwaysHidden],
            controller: world.controller
        )
        await world.settle { !world.isFolder(id) }
        #expect(world.script.asked == 1)
        #expect(world.section(Self.alpha) == .hidden, "the reset's notes leave it where it is")
        #expect(world.section(Self.gamma) == .alwaysHidden)
    }

    // MARK: Swaps

    @Test("During a swap, Ungroup, removal and steal on a folder are refused with the copy; an ordinary group's aren't")
    func swapRefusesDissolving() throws {
        let world = try World()
        let bravo = World.item("Bravo", "B"), delta = World.item("Delta", "D"), xray = World.item("Xray", "X")
        world.run([Self.alpha, Self.gamma, bravo, delta, xray])
        let id = try folder(world)
        world.place(.hidden, bravo, delta, xray)
        let plain = try world.group([bravo, delta])
        let groups = world.groups.snapshot()
        let name = try world.folders.folderName(for: #require(world.groups.groupSet.group(id: id)))
        SwapMemory(sectionsBefore: [:], sectionsSwapped: [:], orderBefore: [:]).save()
        defer { SwapMemory.clear() }

        ungroup(world, id)
        edit(world, taking: [Self.gamma.uniqueIdentifier]) { $0.removeMember(Self.gamma) }
        edit(world) { _ = $0.createGroup(name: nil, items: [Self.alpha, xray]) }
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(id))
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.appState.layoutFeedback.refusal?.title == GroupFolders.swapRefusal(names: [name]).title)
        let members = try #require(world.groups.groupSet.group(id: id)).memberIdentifiers
        #expect(world.appState.layoutFeedback.refusal?.screenTarget?.itemIdentifiers == members, "it carries the folder's members (MB-SEC-056)")

        ungroup(world, plain)
        #expect(world.groups.groupSet.group(id: plain) == nil)
    }

    @Test("The refusal and notice copy names the folder and says nothing changed")
    func swapCopy() {
        let one = GroupFolders.swapRefusal(names: ["Chat"])
        #expect(one.title == String(localized: "“Chat” is a folder, so its group can’t change while items are swapped"))
        #expect(one.message == String(localized: "Swap back first; nothing was changed."))
        #expect(GroupFolders.swapRefusal(names: ["Chat", "Work"]).title == String(localized: "Some folders can’t change while items are swapped"))
        #expect(GroupFolders.groupsChangedRefusal.message == String(localized: "Nothing was changed; try again."))
        let notice = GroupFolders.noLongerFolder("Chat")
        #expect(notice.title == String(localized: "“Chat” is no longer a folder"))
        #expect(notice.message == String(localized: "Its items went back where they were."))
        #expect(!notice.announcesUrgently)
    }

    // MARK: Profiles and the backstop

    @Test("A profile apply that drops a folder's group doesn't restore: its sections win and the notes go")
    func profileApplyDoesNotRestore() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        let id = try folder(world)

        world.groups.apply(.empty)
        await world.waitForFolder(id, false)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.notes(id) == nil)
    }

    @Test("Every manager edit that would drop a folder's group outside the restore is refused")
    func backstopRefuses() throws {
        let world = try World()
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        let auto = World.item("Auto", "U1"), autoTwo = World.item("Auto", "U2")
        world.run([Self.alpha, Self.gamma, xray, yankee, auto, autoTwo])
        let id = try folder(world)
        let other = try world.group([xray, yankee])
        let groups = world.groups.snapshot()

        world.groups.ungroup(.user(id))
        world.groups.removeMember(Self.alpha)
        world.groups.removeMemberIdentifier(Self.gamma.uniqueIdentifier)
        #expect(world.groups.createGroup(name: nil, items: [Self.alpha, auto]) == nil)
        world.groups.add(Self.alpha, to: other)
        world.groups.restore(.empty)
        world.groups.rename(.automatic(auto.tag.namespace), to: "Auto group", members: [auto, autoTwo, Self.alpha])
        #expect(world.groups.userGroupID(for: .automatic(auto.tag.namespace), members: [auto, Self.alpha, Self.gamma]) == nil)
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(id))
        #expect(world.section(Self.alpha) == .hidden)
    }
}
