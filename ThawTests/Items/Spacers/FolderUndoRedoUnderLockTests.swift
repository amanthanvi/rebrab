//
//  FolderUndoRedoUnderLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// Undoing a Folder step whose undo waits for Touch ID (#353): once the grant lands, the undo's inverse is the step's
/// redo, not a new edit, so Redo is there and the history gained no step. The history is strict (groupsByEvent is
/// false) and nothing settles between the undo and its checks except the grant itself.
@MainActor
@Suite("Folder undo and redo under the lock", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct FolderUndoRedoUnderLockTests {
    private typealias World = FolderRestoreWorld

    private static let alpha = World.item("Alpha", "A")
    private static let gamma = World.item("Gamma", "C")
    private static let earlier = "Earlier Edit"

    /// An edit at the bottom of the history, so a test sees exactly what sits on top of it.
    private func recordEarlierEdit(_ world: World) {
        let undoManager = world.undoManager
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: world.groups) { _ in /* Nothing to put back. */ }
        undoManager.setActionName(Self.earlier)
        undoManager.endUndoGrouping()
    }

    /// What the history holds above the earlier edit, top first, undoing each without settling in between.
    private func stepsAbove(_ world: World) -> [String] {
        var names: [String] = []
        while world.undoManager.canUndo, world.undoManager.undoActionName != Self.earlier, names.count < 6 {
            names.append(world.undoManager.undoActionName)
            world.undoManager.undo()
        }
        return names
    }

    private func folderOn(_ world: World, _ id: UUID) {
        LayoutEditUndo.setFolder(
            true, for: .user(id), members: [Self.alpha, Self.gamma], name: "Duo",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
    }

    @Test("Undo of Folder on, whose folder-off waits for Touch ID: after the grant Redo is there and no step was added")
    func undoOfFolderOn() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        recordEarlierEdit(world)
        folderOn(world, id)
        try #require(world.isFolder(id))
        try #require(world.undoManager.canUndo)
        try world.lock(answering: Array(repeating: .granted, count: 6))

        world.undoManager.undo()
        await world.settle { !world.isFolder(id) }
        try #require(!world.isFolder(id), "the grant landed and the folder is off")

        #expect(world.undoManager.canRedo, "the undo's inverse is its redo")
        #expect(world.undoManager.undoActionName == Self.earlier, "no step was added on top of the earlier edit")
        #expect(stepsAbove(world).isEmpty)
    }

    @Test("Undo of Make Folder on an ungrouped selection, whose folder-off waits for Touch ID: Redo is there, no step added")
    func undoOfMakeFolderOnANewGroup() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        recordEarlierEdit(world)
        LayoutSelectionGrouping(items: [Self.alpha, Self.gamma], sectionItems: [Self.alpha, Self.gamma], manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
            .makeFolder(folders: world.folders)
        let id = try #require(world.groups.groupSet.group(containing: Self.alpha.uniqueIdentifier)?.id)
        try #require(world.isFolder(id))
        try world.lock(answering: Array(repeating: .granted, count: 6))

        world.undoManager.undo()
        await world.settle { world.groups.groupSet.groups.isEmpty }
        try #require(world.groups.groupSet.groups.isEmpty, "the grant landed and the grouping is undone")

        #expect(world.undoManager.canRedo, "the undo's inverse is its redo")
        #expect(world.undoManager.undoActionName == Self.earlier, "no step was added on top of the earlier edit")
        #expect(stepsAbove(world).isEmpty)
    }

    @Test("Undo of Folder off, whose folder-on does not wait: Redo is there and no step was added (control)")
    func undoOfFolderOff() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        world.folder(id, true)
        try #require(world.isFolder(id))
        try world.lock(answering: Array(repeating: .granted, count: 6))
        recordEarlierEdit(world)

        // Folder off waits for the grant, outside any event, and registers its step then.
        LayoutEditUndo.setFolder(
            false, for: .user(id), members: [Self.alpha, Self.gamma], name: "Duo",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
        await world.settle { !world.isFolder(id) }
        try #require(!world.isFolder(id))
        try #require(world.undoManager.undoActionName != Self.earlier, "its step landed after the grant")

        world.undoManager.undo()
        await world.settle { world.isFolder(id) }

        #expect(world.isFolder(id), "the undo turned the folder on again")
        #expect(world.undoManager.canRedo)
        #expect(world.undoManager.undoActionName == Self.earlier, "no step was added on top of the earlier edit")
    }

    @Test("Undo, Redo, Undo, Redo of Folder on that waits for Touch ID: the round trip works twice, with no extra step")
    func roundTripOnAnExistingGroup() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        recordEarlierEdit(world)
        folderOn(world, id)
        try world.lock(answering: Array(repeating: .granted, count: 12))

        for round in 1 ... 2 {
            world.undoManager.undo()
            await world.settle { !world.isFolder(id) }
            #expect(!world.isFolder(id), "round \(round): the undo landed after the grant")
            #expect(world.undoManager.canRedo, "round \(round): its redo is there")
            #expect(world.undoManager.undoActionName == Self.earlier, "round \(round): no step was added")

            world.undoManager.redo()
            await world.settle { world.isFolder(id) }
            #expect(world.isFolder(id), "round \(round): the redo ran the step's own work")
            #expect(!world.undoManager.canRedo, "round \(round)")
        }
        // Registered again under the lock, the step names no group now (MB-SEC-056).
        #expect(stepsAbove(world) == [String(localized: "Folder Setting")], "one step above the earlier edit, as at the start")
        await world.settle()
    }

    @Test("The same round trip for Make Folder on an ungrouped selection")
    func roundTripOnANewGroup() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        recordEarlierEdit(world)
        LayoutSelectionGrouping(items: [Self.alpha, Self.gamma], sectionItems: [Self.alpha, Self.gamma], manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
            .makeFolder(folders: world.folders)
        let id = try #require(world.groups.groupSet.group(containing: Self.alpha.uniqueIdentifier)?.id)
        try #require(world.isFolder(id))
        try world.lock(answering: Array(repeating: .granted, count: 12))

        for round in 1 ... 2 {
            world.undoManager.undo()
            await world.settle { world.groups.groupSet.groups.isEmpty }
            #expect(world.groups.groupSet.groups.isEmpty, "round \(round): the undo landed after the grant")
            #expect(world.undoManager.canRedo, "round \(round): its redo is there")
            #expect(world.undoManager.undoActionName == Self.earlier, "round \(round): no step was added")

            world.undoManager.redo()
            await world.settle { !world.groups.groupSet.groups.isEmpty && world.groups.groupSet.groups.first.map { world.isFolder($0.id) } == true }
            let back = world.groups.groupSet.groups.first
            #expect(back.map { world.isFolder($0.id) } == true, "round \(round): the redo made the folder again")
        }
        #expect(stepsAbove(world).count == 1, "one step above the earlier edit, as at the start (Make Folder with nothing to wait for)")
        await world.settle()
    }

    @Test("An edit made while the grant is pending: after it, no step lands on top, and no Redo is offered")
    func newEditWhilePending() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        recordEarlierEdit(world)
        folderOn(world, id)
        try world.lock(answering: Array(repeating: .granted, count: 6))

        world.undoManager.undo()
        // Touch ID is up and unanswered. An unrelated edit, which changes no group, registers meanwhile.
        let undoManager = world.undoManager
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: world.groups) { _ in /* Nothing to put back. */ }
        undoManager.setActionName("Unrelated Edit")
        undoManager.endUndoGrouping()
        await world.settle { !world.isFolder(id) }

        #expect(!world.isFolder(id), "the undo's own work landed")
        #expect(!undoManager.canRedo, "the new edit cleared the redo stack, the placeholder with it")
        #expect(undoManager.undoActionName == "Unrelated Edit", "nothing landed on top of the new edit")
        #expect(stepsAbove(world) == ["Unrelated Edit"])
    }

    @Test("Undo of Folder on with Touch ID dismissed: the folder stays on and no redo is left to run")
    func dismissedUndoLeavesNoRedo() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        recordEarlierEdit(world)
        folderOn(world, id)
        try world.lock(answering: [.dismissed, .dismissed])

        world.undoManager.undo()
        await world.settle { world.script.asked >= 1 }
        await world.settle()

        #expect(world.isFolder(id), "nothing changed")
        #expect(!world.undoManager.canRedo, "the placeholder redo was taken back")
        #expect(world.undoManager.undoActionName == Self.earlier, "the step was used up, and no step was added")
        #expect(stepsAbove(world).isEmpty, "not even an empty one")
    }

    @Test("Undo of Ungroup that waits for Touch ID: after the grant Redo is there and no step was added; the redo ungroups again")
    func undoOfUngroup() async throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha)
        world.place(.alwaysHidden, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        world.folder(id, true)
        try #require(world.isFolder(id))
        recordEarlierEdit(world)
        UngroupUndo.ungroup(.user(id), name: "Duo", manager: world.groups, undoManager: world.undoManager)
        try #require(!world.isFolder(id))
        try world.lock([.alwaysHidden], answering: Array(repeating: .granted, count: 6))

        world.undoManager.undo()
        await world.settle { world.isFolder(id) }
        try #require(world.isFolder(id), "the undo brought the folder back after the grant")

        #expect(world.undoManager.canRedo, "the undo's inverse is its redo")
        #expect(world.undoManager.undoActionName == Self.earlier, "no step was added on top of the earlier edit")

        world.undoManager.redo()
        await world.settle { !world.isFolder(id) }
        #expect(!world.isFolder(id), "the redo ungrouped again")
        #expect(world.undoManager.undoActionName == UngroupUndo.actionName(nil), "registered while the lock is on, it names no group")
    }
}
