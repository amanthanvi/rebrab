//
//  GroupsSectionRemoveMemberUndoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// Settings' "Remove from group" (the Groups tab's minus button) is one undo step, as the Layout tile menu's is (#340):
/// undo brings the member back and reinstates a folder the removal dissolved, and registering it leaves no stale Redo.
@MainActor
@Suite("Settings remove member undo", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct GroupsSectionRemoveMemberUndoTests {
    private typealias World = FolderRestoreWorld
    private typealias Section = MenuBarLayoutGroupsSection

    private static let alpha = World.item("Alpha", "A")
    private static let gamma = World.item("Gamma", "C")
    private static let xray = World.item("Xray", "X")

    private func remove(_ item: MenuBarItem, live: Bool = true, from world: World) {
        Section.removeMember(item.uniqueIdentifier, item: live ? item : nil, manager: world.groups, undoManager: world.undoManager)
    }

    @Test("The removal is one undo step named Remove from Group, and undo brings the member back; redo removes it again")
    func oneStep() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma, Self.xray])
        world.place(.visible, Self.alpha, Self.gamma, Self.xray)
        let id = try world.group([Self.alpha, Self.gamma, Self.xray])
        let before = world.groups.snapshot()

        remove(Self.gamma, from: world)
        try #require(world.groups.groupSet.group(id: id)?.contains(Self.gamma.uniqueIdentifier) == false)
        #expect(world.undoManager.undoActionName == String(localized: "Remove from Group"))

        world.undoManager.undo()
        #expect(world.groups.snapshot() == before)
        #expect(!world.undoManager.canUndo, "the removal was one step")
        #expect(world.undoManager.canRedo)

        world.undoManager.redo()
        #expect(world.groups.groupSet.group(id: id)?.contains(Self.gamma.uniqueIdentifier) == false)
    }

    @Test("A removal that dissolves a two-member folder, then undo: the folder is back with both members in Hidden")
    func undoReinstatesAFolder() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        let id = try world.group([Self.alpha, Self.gamma])
        world.folder(id, true)
        try #require(world.section(Self.alpha) == .hidden)
        let groups = world.groups.snapshot()
        let notes = try #require(world.notes(id))

        remove(Self.gamma, from: world)
        try #require(!world.isFolder(id), "a folder left with one member goes")
        try #require(world.section(Self.alpha) == .visible, "its last member is put back first")

        world.undoManager.undo()
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(id))
        #expect(world.notes(id) == notes)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .hidden)
    }

    @Test("A member with no live item is removed by its identifier, in the same one step")
    func withoutALiveItem() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma, Self.xray])
        world.place(.visible, Self.alpha, Self.gamma, Self.xray)
        let id = try world.group([Self.alpha, Self.gamma, Self.xray])
        let before = world.groups.snapshot()
        world.run([Self.alpha, Self.xray])

        remove(Self.gamma, live: false, from: world)
        try #require(world.groups.groupSet.group(id: id)?.contains(Self.gamma.uniqueIdentifier) == false)
        #expect(world.undoManager.undoActionName == String(localized: "Remove from Group"))

        world.undoManager.undo()
        #expect(world.groups.snapshot() == before)
        #expect(!world.undoManager.canUndo)
    }

    @Test("After the removal Redo offers nothing stale: an earlier edit's redo on a group that is gone is cleared")
    func noStaleRedo() throws {
        let world = try World()
        world.run([Self.alpha, Self.gamma, Self.xray])
        world.place(.visible, Self.alpha, Self.gamma, Self.xray)
        _ = try world.group([Self.alpha, Self.gamma, Self.xray])

        // The tile menu's removal, undone: its redo is on the stack, as in #340's live run.
        LayoutEditUndo.editGroups(String(localized: "Remove from Group"), manager: world.groups, undoManager: world.undoManager, taking: [Self.xray.uniqueIdentifier]) {
            $0.removeMember(Self.xray)
        }
        world.undoManager.undo()
        try #require(world.undoManager.canRedo)

        remove(Self.alpha, from: world)
        #expect(!world.undoManager.canRedo, "registering the removal's step cleared it")
        #expect(world.undoManager.canUndo)
    }
}
