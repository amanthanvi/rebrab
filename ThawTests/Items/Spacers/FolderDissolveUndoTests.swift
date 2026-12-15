//
//  FolderDissolveUndoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #300's undo: undoing an edit that dissolved a folder makes it one again exactly (GroupFolders.reinstate), with each
/// member the dissolve moved, and that's still where it went, back in Hidden; an undo or redo whose groups drop a folder
/// puts its members back first. Unless a test says otherwise, a member was in Visible before.
@MainActor
@Suite("Folder dissolve undo", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct FolderDissolveUndoTests {
    private typealias World = FolderRestoreWorld

    private static let alpha = World.item("Alpha", "A")
    private static let gamma = World.item("Gamma", "C")

    private func folder(_ world: World, _ items: [MenuBarItem] = [alpha, gamma]) throws -> UUID {
        let id = try world.group(items)
        world.folder(id, true)
        for item in items {
            try #require(world.section(item) == .hidden)
        }
        return id
    }

    private func ungroup(_ world: World, _ id: UUID) {
        world.undoManager.beginUndoGrouping()
        UngroupUndo.ungroup(.user(id), name: "Duo", manager: world.groups, undoManager: world.undoManager)
        world.undoManager.endUndoGrouping()
    }

    @Test("Ungroup, then undo: the folder is back with its notes and icon, its members in Hidden; redo ungroups again")
    func undoUngroupReinstates() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha)
        world.place(.alwaysHidden, Self.gamma)
        let id = try folder(world)
        let style = GroupFolders.Style(symbol: "star")
        world.folders.setStyle(style, for: id)
        let notes = try #require(world.notes(id))
        let groups = world.groups.snapshot()

        ungroup(world, id)
        try #require(world.section(Self.alpha) == .visible)
        try #require(world.section(Self.gamma) == .alwaysHidden)

        world.undoManager.undo()
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(id))
        #expect(world.notes(id) == notes)
        #expect(world.folders.style(for: id) == style)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .hidden)
        #expect(world.undoManager.canRedo)

        world.undoManager.redo()
        #expect(!world.isFolder(id))
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.gamma) == .alwaysHidden)
    }

    @Test("Undo of Ungroup puts a member that isn't running back in Hidden, by its identifier")
    func undoUngroupNotRunning() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try folder(world)
        world.run([Self.alpha])

        ungroup(world, id)
        try #require(world.section(Self.gamma) == .visible, "put back by its identifier")
        world.undoManager.undo()
        #expect(world.isFolder(id))
        #expect(world.section(Self.gamma) == .hidden)
        #expect(world.section(Self.alpha) == .hidden)
    }

    @Test("A member moved to Always Hidden while in the folder stays there through Ungroup and its undo")
    func undoUngroupAlwaysHidden() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try folder(world)
        world.place(.alwaysHidden, Self.gamma)

        ungroup(world, id)
        try #require(world.section(Self.alpha) == .visible)
        try #require(world.section(Self.gamma) == .alwaysHidden)
        world.undoManager.undo()
        #expect(world.isFolder(id))
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .alwaysHidden)
    }

    @Test("Undo of Ungroup during a swap is refused before anything changes")
    func undoUngroupSwapRefuses() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try folder(world)
        ungroup(world, id)
        let groups = world.groups.snapshot()
        SwapMemory(sectionsBefore: [:], sectionsSwapped: [:], orderBefore: [:]).save()
        defer { SwapMemory.clear() }

        world.undoManager.undo()
        #expect(world.groups.snapshot() == groups)
        #expect(!world.isFolder(id))
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.appState.layoutFeedback.refusal != nil)
    }

    @Test("Undo of Ungroup with its Touch ID dismissed changes nothing")
    func undoUngroupCancel() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha)
        world.place(.alwaysHidden, Self.gamma)
        let id = try folder(world)
        ungroup(world, id)
        let groups = world.groups.snapshot()
        try world.lock([.alwaysHidden], answering: [.dismissed])

        world.undoManager.undo()
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.script.asked == 1)
        #expect(world.groups.snapshot() == groups)
        #expect(!world.isFolder(id))
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.gamma) == .alwaysHidden)
    }

    @Test("Make Folder that dissolved a folder, then undo under the lock: both folders as they were, no member stranded")
    func makeFolderUndoUnderLock() async throws {
        let world = try World()
        let xray = World.item("Xray", "X")
        world.run([Self.alpha, Self.gamma, xray])
        world.place(.visible, Self.alpha, Self.gamma)
        let old = try folder(world)
        world.place(.hidden, xray)
        let groups = world.groups.snapshot()
        try world.lock(answering: [.granted, .granted])

        let section = [Self.alpha, Self.gamma, xray]
        LayoutSelectionGrouping(items: [Self.alpha, xray], sectionItems: section, manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
            .makeFolder(folders: world.folders)
        let made = { world.groups.groupSet.group(containing: xray.uniqueIdentifier)?.id }
        await world.settle { made().map(world.isFolder) == true }
        try #require(world.section(Self.gamma) == .visible)

        world.undoManager.undo()
        await world.settle { world.isFolder(old) }
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(old))
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .hidden)
        #expect(world.section(xray) == .hidden)
        #expect(!world.undoManager.canUndo, "Make Folder was one step")
    }

    @Test("Group With, Folder on through Settings' switch (no undo), then undo the grouping: the members go back first")
    func settingsSwitchThenUndoGrouping() throws {
        let world = try World()
        let xray = World.item("Xray", "X")
        world.run([Self.alpha, xray])
        world.place(.visible, Self.alpha, xray)

        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.editGroups("Group Items", manager: world.groups, undoManager: world.undoManager) {
            _ = $0.createGroup(name: nil, items: [Self.alpha, xray])
        }
        world.undoManager.endUndoGrouping()
        let id = try #require(world.groups.groupSet.group(containing: xray.uniqueIdentifier)?.id)
        world.folder(id, true)
        try #require(world.section(Self.alpha) == .hidden)

        world.undoManager.undo()
        #expect(world.groups.groupSet.groups.isEmpty)
        #expect(!world.isFolder(id))
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(xray) == .visible)
    }

    @Test("Remove from Group that dissolved a folder, then undo: the folder is back with its members in Hidden")
    func undoRemoveBringsFolderBack() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try folder(world)
        let notes = try #require(world.notes(id))

        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.editGroups("Remove from Group", manager: world.groups, undoManager: world.undoManager, taking: [Self.gamma.uniqueIdentifier]) {
            $0.removeMember(Self.gamma)
        }
        world.undoManager.endUndoGrouping()
        try #require(world.section(Self.alpha) == .visible)

        world.undoManager.undo()
        #expect(world.isFolder(id))
        #expect(world.notes(id) == notes)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .hidden)
    }

    @Test("A user folder's Folder on that took in an app's item: its undo gives the groups back only after Touch ID")
    func setFolderUndoAppliesBeforeOnCompletion() async throws {
        let world = try World()
        let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2")
        world.run([apple, appleTwo, Self.gamma])
        world.place(.visible, apple, appleTwo, Self.gamma)
        let id = try world.group([apple, Self.gamma])
        let groups = world.groups.snapshot()

        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.setFolder(
            true, for: .user(id), members: [apple, Self.gamma], name: "Duo",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
        world.undoManager.endUndoGrouping()
        try #require(world.groups.groupSet.group(id: id)?.contains(appleTwo.uniqueIdentifier) == true)
        try world.lock(answering: [.granted])

        world.undoManager.undo()
        #expect(world.groups.snapshot() != groups, "the groups wait for the folder to go off")
        #expect(world.isFolder(id))
        await world.settle { !world.isFolder(id) }
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(apple) == .visible)
        #expect(world.section(appleTwo) == .visible)
        #expect(world.section(Self.gamma) == .visible)
    }
}
