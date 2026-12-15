//
//  GroupsSectionRenameUndoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// Settings' group row renames through one undo step, as the Layout editor's edits do: undo restores the old name,
/// redo reapplies it, and the action name is the editor's.
@MainActor
@Suite("Settings group rename undo", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct GroupsSectionRenameUndoTests {
    private typealias World = FolderRestoreWorld
    private typealias Section = MenuBarLayoutGroupsSection

    private static let alpha = World.item("Alpha", "A")
    private static let gamma = World.item("Gamma", "C")

    private func twoMembers() throws -> (World, UUID) {
        let world = try World()
        world.run([Self.alpha, Self.gamma])
        world.place(.visible, Self.alpha, Self.gamma)
        return (world, try world.group([Self.alpha, Self.gamma]))
    }

    private func name(of id: UUID, in world: World) -> String? { world.groups.groupSet.group(id: id)?.name }

    @Test("A rename is one undo step named Rename Group; undo restores the old name and redo reapplies the new one")
    func renameOneStep() throws {
        let (world, id) = try twoMembers()
        Section.rename(id, to: "Tools", manager: world.groups, undoManager: world.undoManager)
        try #require(name(of: id, in: world) == "Tools")
        #expect(world.undoManager.undoActionName == String(localized: "Rename Group"))

        Section.rename(id, to: "Utilities", manager: world.groups, undoManager: world.undoManager)
        try #require(name(of: id, in: world) == "Utilities")

        world.undoManager.undo()
        #expect(name(of: id, in: world) == "Tools", "one step undoes one rename")
        world.undoManager.undo()
        #expect(name(of: id, in: world) == nil)
        #expect(!world.undoManager.canUndo)

        world.undoManager.redo()
        #expect(name(of: id, in: world) == "Tools")
        world.undoManager.redo()
        #expect(name(of: id, in: world) == "Utilities")
    }

    @Test("A rename changes no membership, so it never dissolves a folder: the folder, its members and sections stay")
    func renameKeepsAFolder() throws {
        let (world, id) = try twoMembers()
        world.folder(id, true)
        try #require(world.isFolder(id))
        let members = world.groups.groupSet.group(id: id)?.memberIdentifiers

        Section.rename(id, to: "Tools", manager: world.groups, undoManager: world.undoManager)
        #expect(world.isFolder(id))
        #expect(world.groups.groupSet.group(id: id)?.memberIdentifiers == members)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .hidden)

        world.undoManager.undo()
        #expect(world.isFolder(id))
        #expect(name(of: id, in: world) == nil)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.gamma) == .hidden)
    }

    @Test("Committing the name it already has registers no step")
    func unchangedRename() throws {
        let (world, id) = try twoMembers()
        Section.rename(id, to: "Tools", manager: world.groups, undoManager: world.undoManager)
        world.undoManager.removeAllActions()

        Section.rename(id, to: "Tools", manager: world.groups, undoManager: world.undoManager)
        #expect(!world.undoManager.canUndo)
    }
}
