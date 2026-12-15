//
//  FolderAutomaticUndoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #301: "Show as a Folder" on an app's automatic group turns it into a user group and a folder in one step. Its undo
/// turns that folder off through #291's restore and gives the automatic group back; its redo turns the automatic
/// group's folder on again, and undo works again after it. Any folder's undo registered after Touch ID (#291's Folder off
/// too) goes in an undo group of its own, as an undo manager that doesn't group by event requires.
@MainActor
@Suite("Folder undo for an automatic group", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct FolderAutomaticUndoTests {
    private typealias World = FolderRestoreWorld

    /// The app's two items, which group automatically by their shared namespace.
    private static let first = World.item("Auto", "A1")
    private static let second = World.item("Auto", "A2")
    private static let origin = MenuBarItemGroupOrigin.automatic(first.tag.namespace)

    /// The one folder there is, or nil.
    private func folderID(_ world: World) -> UUID? {
        world.groups.groupSet.groups.first { world.isFolder($0.id) }?.id
    }

    private func showAsFolder(_ world: World) {
        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.setFolder(
            true, for: Self.origin, members: [Self.first, Self.second], name: "Auto",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
        world.undoManager.endUndoGrouping()
    }

    @Test("Undo puts the items back and the automatic group with them; redo hides them again; undo works again")
    func undoAndRedo() throws {
        let world = try World()
        world.run([Self.first, Self.second])
        world.place(.visible, Self.first)
        world.place(.alwaysHidden, Self.second)
        let groupsBefore = world.groups.snapshot()

        showAsFolder(world)
        let id = try #require(folderID(world), "Folder on made the automatic group a user group and a folder")
        #expect(world.section(Self.first) == .hidden)
        #expect(world.section(Self.second) == .hidden)
        #expect(world.undoManager.canUndo, "an undo is registered (#301)")

        world.undoManager.undo()
        #expect(!world.isFolder(id))
        #expect(world.section(Self.first) == .visible, "put back through #291's restore")
        #expect(world.section(Self.second) == .alwaysHidden)
        #expect(world.groups.snapshot() == groupsBefore, "the automatic group is back, with no user group left")
        #expect(world.undoManager.canRedo)

        world.undoManager.redo()
        let again = try #require(folderID(world), "redo turned the automatic group's folder on again")
        #expect(world.section(Self.first) == .hidden)
        #expect(world.section(Self.second) == .hidden)

        world.undoManager.undo()
        #expect(!world.isFolder(again))
        #expect(world.section(Self.first) == .visible)
        #expect(world.section(Self.second) == .alwaysHidden)
        #expect(world.groups.snapshot() == groupsBefore)
    }

    /// A scratch folder for the folders' pictures, so Set Aside reads none of the test build's own.
    private static func iconFolder() throws -> URL {
        let icons = FileManager.default.temporaryDirectory.appending(path: "FolderAutomaticUndo-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        return icons
    }

    /// The app's two items, with saved groups a newer version wrote, set aside to none: profiles' groups protected (#460).
    private func setAsideWorld(icons: URL) throws -> World {
        Defaults.set(Data("{\"version\":99,\"groups\":[]}".utf8), forKey: .menuBarItemGroups)
        let world = try GroupFolderIcons.$directoryForTesting.withValue(icons) { try World() }
        world.run([Self.first, Self.second])
        world.place(.visible, Self.first, Self.second)
        try world.folders.setAsideUnreadable()
        try #require(world.groups.readableSnapshot == nil)
        return world
    }

    private static var protectionSaved: Bool {
        Defaults.store.bool(forKey: GroupsSetAsideProtection.key)
    }

    /// #460 with #475: after a Set Aside that left no groups, profiles' groups stay protected (no readableSnapshot), but
    /// the group store is writable, so a folder transaction is admitted, and its group edit ends the protection.
    @Test("After a Set Aside leaves no groups, Show as a Folder still works, and ends the profiles' protection")
    func folderOnAfterSetAside() throws {
        let icons = try Self.iconFolder()
        defer { try? FileManager.default.removeItem(at: icons) }
        let world = try setAsideWorld(icons: icons)

        showAsFolder(world)

        #expect(folderID(world) != nil, "the store is writable, so the folder transaction is admitted")
        #expect(world.groups.readableSnapshot != nil, "its group edit ends the protection")
    }

    /// #460, S1 of the second re-check: a Show as a Folder whose move is refused after its checks takes its group edit
    /// back, to the Set Aside's none, and the protection that edit ended comes back with it.
    @Test("After a Set Aside leaves no groups, a Show as a Folder taken back keeps the profiles' protection")
    func takenBackFolderOnKeepsProtection() async throws {
        let icons = try Self.iconFolder()
        defer { try? FileManager.default.removeItem(at: icons) }
        let world = try setAsideWorld(icons: icons)
        world.context.refusesMoves = true

        showAsFolder(world)
        await world.settle()

        #expect(folderID(world) == nil, "the move was refused, so the group edit was taken back")
        #expect(world.groups.snapshot() == .empty)
        #expect(world.groups.readableSnapshot == nil, "back to the Set Aside's none, and protected again")
        #expect(Self.protectionSaved)
        #expect(MenuBarItemGroupManager().readableSnapshot == nil, "at the next launch too")
    }

    /// #460, S1: an undo back to the Set Aside's none brings the protection back, as a take-back does. Deleting the last
    /// group is an edit of its own, not a way back, so the groups stay the user's.
    @Test("After a Set Aside leaves no groups, undoing the first group edit brings the protection back; deleting the last group doesn't",
          arguments: [false, true])
    func undoToNoneBringsProtectionBack(deletes: Bool) async throws {
        let icons = try Self.iconFolder()
        defer { try? FileManager.default.removeItem(at: icons) }
        let world = try setAsideWorld(icons: icons)
        LayoutEditUndo.editGroups("Group", manager: world.groups, undoManager: world.undoManager) { _ = $0.createGroup(name: "Duo", items: [Self.first, Self.second]) }
        let id = try #require(world.groups.groupSet.groups.first?.id)
        try #require(world.groups.readableSnapshot != nil, "the first group edit ends the protection")
        try #require(!Self.protectionSaved)

        if deletes {
            LayoutEditUndo.editGroups("Ungroup", manager: world.groups, undoManager: world.undoManager) { $0.ungroup(.user(id)) }
        } else {
            world.undoManager.undo()
        }
        await world.settle { world.groups.snapshot() == .empty }

        #expect(world.groups.snapshot() == .empty)
        #expect((world.groups.readableSnapshot == nil) == !deletes)
        #expect(Self.protectionSaved == !deletes)
        #expect((MenuBarItemGroupManager().readableSnapshot == nil) == !deletes, "at the next launch too")
    }

    @Test("With Hidden locked, the undo waits for Touch ID, then puts the items back and the automatic group with them")
    func undoWaitsForTheLock() async throws {
        let world = try World()
        world.run([Self.first, Self.second])
        world.place(.visible, Self.first, Self.second)
        let groupsBefore = world.groups.snapshot()
        showAsFolder(world)
        let id = try #require(folderID(world))

        try world.lock(answering: [.granted])
        world.undoManager.undo()
        await world.settle { !world.isFolder(id) }
        #expect(world.script.asked == 1)
        #expect(world.section(Self.first) == .visible)
        #expect(world.section(Self.second) == .visible)
        #expect(world.groups.snapshot() == groupsBefore, "the groups come back only once the folder is off")
    }

    @Test("A user folder's Folder off, waiting for Touch ID, registers its undo once granted, in its own undo group")
    func folderOffWaitsThenRegisters() async throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)
        try #require(world.section(alpha) == .hidden)
        // As the test's undo manager doesn't group by event, a registration outside a group would throw.
        #expect(!world.undoManager.groupsByEvent)

        try world.lock(answering: [.granted])
        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.setFolder(
            false, for: .user(id), members: [alpha, gamma], name: "Duo",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
        world.undoManager.endUndoGrouping()
        await world.settle { !world.isFolder(id) }
        #expect(world.script.asked == 1)
        #expect(world.section(alpha) == .visible)
        #expect(world.undoManager.canUndo, "registered after the grant, outside the event that asked")
        // A lock is on, so the step names no group (MB-SEC-056).
        #expect(world.undoManager.undoActionName == String(localized: "Folder Setting"))

        world.undoManager.undo()
        #expect(world.isFolder(id))
        #expect(world.section(alpha) == .hidden)
    }
}
