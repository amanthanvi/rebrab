//
//  MakeFolderStepTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// Make Folder is one undo step named Make Folder, also when its Folder on has to wait for Touch ID (#348): turning a
/// group into a folder can take an app's item out of another folder, whose other member then goes back first, out of
/// a locked section. The history is strict (groupsByEvent is false): each registration lands in the group the code
/// under test opened, as it does after an authorization in the app, outside the event that asked.
@MainActor
@Suite("Make Folder steps", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct MakeFolderStepTests {
    private typealias World = FolderRestoreWorld

    /// A folder of Apple's first item and Bravo, in Hidden (locked); Apple's second item and Zulu, in Visible.
    @MainActor
    private struct Setup {
        let world: World
        let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2"), bravo = World.item("Bravo", "B")
        let zulu = World.item("Zulu", "Z")
        let source: UUID

        /// answering: how Touch ID is answered, or nil for no lock.
        init(answering outcomes: [RevealGate.Outcome]?) throws {
            world = try World()
            world.run([apple, bravo, zulu])
            world.place(.visible, apple, bravo)
            source = try world.group([apple, bravo])
            world.folder(source, true)
            try #require(world.section(apple) == .hidden)
            world.run([apple, appleTwo, bravo, zulu])
            world.place(.visible, appleTwo, zulu)
            if let outcomes {
                try world.lock(answering: outcomes)
            }
        }

        var selection: [MenuBarItem] {
            [appleTwo, zulu]
        }

        func grouping() -> LayoutSelectionGrouping {
            LayoutSelectionGrouping(items: selection, sectionItems: [apple, appleTwo, bravo, zulu], manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
        }

        /// The group the selection is in, once there is one.
        var target: UUID? {
            world.groups.groupSet.group(containing: appleTwo.uniqueIdentifier)?.id
        }
    }

    /// The names of the steps the history holds, top first, undoing each. Nothing settles in between: an undo that waits
    /// for Touch ID registers its inverse once it's granted, which would be counted as a step of its own.
    private func steps(_ world: World) async -> [String] {
        var names: [String] = []
        for _ in 0 ..< 6 where world.undoManager.canUndo {
            names.append(world.undoManager.undoActionName)
            world.undoManager.undo()
        }
        await world.settle()
        return names
    }

    @Test("A group that Folder on takes a folder's item for, with Hidden locked: after the grant, one step named Make Folder")
    func existingGroupUnderLock() async throws {
        let setup = try Setup(answering: Array(repeating: .granted, count: 8))
        let id = try setup.world.group(setup.selection)
        setup.world.undoManager.removeAllActions()

        setup.grouping().makeFolder(folders: setup.world.folders)
        await setup.world.settle { setup.world.isFolder(id) }
        try #require(setup.world.isFolder(id))
        try #require(!setup.world.isFolder(setup.source), "the other folder lost its item and went")

        let names = await steps(setup.world)
        #expect(names == [String(localized: "Make Folder")], "one step, not an empty one and a later one: \(names)")
    }

    @Test("An ungrouped selection made a folder the same way, after the grant: the grouping, then Make Folder; no empty step")
    func newGroupUnderLock() async throws {
        let setup = try Setup(answering: Array(repeating: .granted, count: 8))
        setup.world.undoManager.removeAllActions()

        setup.grouping().makeFolder(folders: setup.world.folders)
        await setup.world.settle { setup.target.map(setup.world.isFolder) == true }
        let id = try #require(setup.target)
        try #require(setup.world.isFolder(id))

        let names = await steps(setup.world)
        #expect(names == [String(localized: "Make Folder"), String(localized: "Group \(2) Items")], "\(names)")
    }

    @Test("Touch ID dismissed: the group is not a folder and no step was registered for it")
    func existingGroupDismissed() async throws {
        let setup = try Setup(answering: [.dismissed, .dismissed])
        let id = try setup.world.group(setup.selection)
        setup.world.undoManager.removeAllActions()

        setup.grouping().makeFolder(folders: setup.world.folders)
        await setup.world.settle { setup.world.script.asked >= 1 }
        await setup.world.settle()

        #expect(!setup.world.isFolder(id))
        #expect(setup.world.isFolder(setup.source), "the other folder kept its item")
        #expect(!setup.world.undoManager.canUndo, "nothing happened, so no step, not even an empty one")
    }

    @Test("With nothing to wait for, Make Folder on an existing group is one step named Make Folder")
    func existingGroupNoWait() async throws {
        let setup = try Setup(answering: nil)
        let id = try setup.world.group(setup.selection)
        setup.world.undoManager.removeAllActions()

        setup.grouping().makeFolder(folders: setup.world.folders)
        try #require(setup.world.isFolder(id))

        let names = await steps(setup.world)
        #expect(names == [String(localized: "Make Folder")], "\(names)")
    }
}
