//
//  FolderOnUndoReinstateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #360: a Folder on that takes an app's item out of folder H dissolves H; its undo makes H a folder again, with its
/// members back where it had them, its notes and its style, when that lands at once. When it would have to ask for
/// Touch ID, H comes back as a plain group, as before, so nothing waits after the Folder off. Unless a test says
/// otherwise, H = {Apple's A1, B} is a folder made from Visible, and G = {Apple's A2, Z} is a group in Visible.
@MainActor
@Suite("Folder on's undo reinstates the folders it dissolved", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct FolderOnUndoReinstateTests {
    private typealias World = FolderRestoreWorld

    private static let apple = World.item("Apple", "A1")
    private static let appleTwo = World.item("Apple", "A2")
    private static let alpha = World.item("Alpha", "A")
    private static let bravo = World.item("Bravo", "B")
    private static let charlie = World.item("Charlie", "C")
    private static let zulu = World.item("Zulu", "Z")

    @MainActor
    private struct Setup {
        let world: World
        /// H, the folder G's Folder on dissolves.
        let other: UUID
        /// G, the group turned into a folder.
        let target: UUID
        let notes: FolderPriorSections.Entry?
        let groups: MenuBarItemGroupSet
    }

    /// H made a folder from Visible, with B from bBefore; G = {A2, Z} grouped in Visible. Nothing locked yet.
    private func setUp(_ world: World, bBefore: MenuBarSectionName = .visible) throws -> Setup {
        world.run([Self.apple, Self.bravo, Self.zulu])
        world.place(.visible, Self.apple)
        world.place(bBefore, Self.bravo)
        let other = try world.group([Self.apple, Self.bravo])
        world.folder(other, true)
        try #require(world.isFolder(other))
        try #require(world.section(Self.apple) == .hidden && world.section(Self.bravo) == .hidden)
        world.run([Self.apple, Self.appleTwo, Self.bravo, Self.zulu])
        world.place(.visible, Self.appleTwo, Self.zulu)
        let target = try world.group([Self.appleTwo, Self.zulu])
        return Setup(world: world, other: other, target: target, notes: world.notes(other), groups: world.groups.snapshot())
    }

    /// G's Folder on, as Layout and the item editor run it, in one undo group.
    private func folderOn(_ setup: Setup) {
        let world = setup.world
        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.setFolder(
            true, for: .user(setup.target), members: [Self.appleTwo, Self.zulu], name: "Duo",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
        world.undoManager.endUndoGrouping()
    }

    /// Make Folder on G's selection, as Layout's menus run it.
    private func makeFolder(_ world: World, _ items: [MenuBarItem], in section: [MenuBarItem]) {
        LayoutSelectionGrouping(items: items, sectionItems: section, manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
            .makeFolder(folders: world.folders)
    }

    /// H is a folder again, as it was before G's Folder on, with B back in Hidden.
    private func expectReinstated(_ setup: Setup) {
        let world = setup.world
        #expect(world.isFolder(setup.other))
        #expect(world.notes(setup.other) == setup.notes)
        #expect(world.section(Self.apple) == .hidden)
        #expect(world.section(Self.bravo) == .hidden)
        #expect(!world.isFolder(setup.target))
        #expect(world.groups.snapshot() == setup.groups)
    }

    @Test("G's Folder on taking A1 from folder H: its undo makes H a folder again, with B back in Hidden")
    func folderOnOfAGroup() async throws {
        let setup = try setUp(World())
        let world = setup.world
        folderOn(setup)
        try #require(world.isFolder(setup.target))
        try #require(!world.isFolder(setup.other), "G took A1, so H went")
        try #require(world.section(Self.bravo) == .visible, "H's dissolve put B back")

        world.undoManager.undo()
        await world.settle { world.isFolder(setup.other) }
        expectReinstated(setup)
        #expect(world.section(Self.appleTwo) == .visible)
        #expect(world.section(Self.zulu) == .visible)
        #expect(world.undoManager.canRedo)
    }

    @Test("Redo dissolves H again, and undoing that reinstates it again, from the redo's own dissolve")
    func redoThenUndoAgain() async throws {
        let setup = try setUp(World())
        let world = setup.world
        folderOn(setup)
        world.undoManager.undo()
        await world.settle { world.isFolder(setup.other) }
        try #require(world.isFolder(setup.other))

        world.undoManager.redo()
        await world.settle { world.isFolder(setup.target) }
        #expect(world.isFolder(setup.target))
        #expect(!world.isFolder(setup.other), "the redo's Folder on took A1 again")
        #expect(world.section(Self.bravo) == .visible)

        world.undoManager.undo()
        await world.settle { world.isFolder(setup.other) }
        expectReinstated(setup)
    }

    @Test("An automatic group's Folder on (#301) taking its app's item from H: undo reinstates H and gives the automatic group back")
    func automaticGroup() async throws {
        let world = try World()
        let first = World.item("Auto", "U1"), second = World.item("Auto", "U2"), third = World.item("Auto", "U3")
        world.run([third, Self.bravo])
        world.place(.visible, third, Self.bravo)
        let other = try world.group([third, Self.bravo])
        world.folder(other, true)
        let notes = world.notes(other)
        world.run([first, second, third, Self.bravo])
        world.place(.visible, first, second)
        let groups = world.groups.snapshot()

        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.setFolder(
            true, for: .automatic(first.tag.namespace), members: [first, second], name: "Auto",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
        world.undoManager.endUndoGrouping()
        try #require(!world.isFolder(other), "the automatic group's Folder on took U3, so H went")

        world.undoManager.undo()
        await world.settle { world.isFolder(other) }
        #expect(world.isFolder(other))
        #expect(world.notes(other) == notes)
        #expect(world.section(third) == .hidden)
        #expect(world.section(Self.bravo) == .hidden)
        #expect(world.section(first) == .visible)
        #expect(world.groups.snapshot() == groups, "the automatic group is back, with no user group left")
    }

    @Test("A member moved by hand between the dissolve and the undo stays where it was put; H is still a folder")
    func movedSince() async throws {
        let setup = try setUp(World())
        let world = setup.world
        folderOn(setup)
        try #require(world.section(Self.bravo) == .visible)
        world.place(.alwaysHidden, Self.bravo)

        world.undoManager.undo()
        await world.settle { world.isFolder(setup.other) }
        #expect(world.isFolder(setup.other))
        #expect(world.section(Self.bravo) == .alwaysHidden, "the user's own move stands")
        #expect(world.section(Self.apple) == .hidden)
    }

    @Test("H's picture comes back with it, and its file is still on disk")
    func picture() async throws {
        let icons = FileManager.default.temporaryDirectory.appending(path: "FolderOnUndoReinstate-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: icons) }
        let setup = try GroupFolderIcons.$directoryForTesting.withValue(icons) { try setUp(World()) }
        let world = setup.world
        let source = icons.appending(path: "source.png")
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        try #require(rep.representation(using: .png, properties: [:])).write(to: source)
        let name = try GroupFolderIcons.importImage(from: source, into: icons)
        let style = GroupFolders.Style(imageName: name)
        world.folders.setStyle(style, for: setup.other)
        let file = try #require(GroupFolderIcons.fileURL(forName: name, in: icons))

        folderOn(setup)
        try #require(!world.isFolder(setup.other))
        world.undoManager.undo()
        await world.settle { world.isFolder(setup.other) }
        #expect(world.isFolder(setup.other))
        #expect(world.folders.style(for: setup.other) == style)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Hidden locked, Make Folder on G: undoing it asks once, for the Folder off, and H comes back inside that grant")
    func lockedReinstateNeedNotAsk() async throws {
        let setup = try setUp(World())
        let world = setup.world
        try world.lock(answering: Array(repeating: .granted, count: 4))
        makeFolder(world, [Self.appleTwo, Self.zulu], in: [Self.apple, Self.appleTwo, Self.bravo, Self.zulu])
        await world.settle { world.isFolder(setup.target) }
        try #require(world.isFolder(setup.target))
        try #require(world.script.asked == 1, "H's dissolve took B out of locked Hidden")

        world.undoManager.undo()
        await world.settle { world.isFolder(setup.other) }
        expectReinstated(setup)
        #expect(world.script.asked == 2, "the Folder off asked; B came back from Visible, which isn't locked, so nothing more")
        #expect(world.section(Self.appleTwo) == .visible)
    }

    @Test("Pin: the lock-on fallback. B is behind a locked Always Hidden, so H comes back a plain group, as before #360, with no extra prompt")
    func lockedFallback() async throws {
        let setup = try setUp(World(), bBefore: .alwaysHidden)
        let world = setup.world
        try world.lock([.hidden, .alwaysHidden], answering: Array(repeating: .granted, count: 4))
        makeFolder(world, [Self.appleTwo, Self.zulu], in: [Self.apple, Self.appleTwo, Self.bravo, Self.zulu])
        await world.settle { world.isFolder(setup.target) }
        try #require(world.isFolder(setup.target))
        try #require(world.section(Self.bravo) == .alwaysHidden)
        let asked = world.script.asked

        world.undoManager.undo()
        await world.settle { !world.isFolder(setup.target) }
        await world.settle()
        #expect(world.script.asked == asked + 1, "only the Folder off asked")
        #expect(!world.isFolder(setup.other), "reinstating would have asked for B, so H is a plain group")
        #expect(world.groups.snapshot() == setup.groups)
        #expect(world.section(Self.bravo) == .alwaysHidden)
        #expect(world.section(Self.apple) == .hidden)
    }

    @Test("A one-step Make Folder that dissolved F and H, both members from a locked Always Hidden: one prompt, F back, H a plain group, no race")
    func oneStepNoRace() async throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.apple, Self.charlie])
        world.place(.visible, Self.alpha, Self.apple)
        world.place(.alwaysHidden, Self.bravo, Self.charlie)
        let first = try world.group([Self.alpha, Self.bravo])
        world.folder(first, true)
        let second = try world.group([Self.apple, Self.charlie])
        world.folder(second, true)
        world.run([Self.alpha, Self.bravo, Self.apple, Self.appleTwo, Self.charlie])
        world.place(.hidden, Self.appleTwo)
        let groups = world.groups.snapshot()
        try world.lock([.alwaysHidden], answering: Array(repeating: .granted, count: 4))

        makeFolder(world, [Self.alpha, Self.appleTwo], in: [Self.alpha, Self.bravo, Self.apple, Self.appleTwo, Self.charlie])
        try #require(!world.isFolder(first) && !world.isFolder(second))
        try #require(world.script.asked == 0, "nothing left a locked section: one step, at once")
        try #require(world.section(Self.bravo) == .alwaysHidden && world.section(Self.charlie) == .alwaysHidden)

        world.undoManager.undo()
        await world.settle { world.isFolder(first) }
        await world.settle()
        #expect(world.script.asked == 1, "F's reinstate asked; H's didn't try")
        #expect(world.isFolder(first))
        #expect(world.section(Self.bravo) == .hidden)
        #expect(!world.isFolder(second), "reinstating H would have asked, so it's a plain group")
        #expect(world.section(Self.charlie) == .alwaysHidden)
        #expect(world.groups.snapshot() == groups)
        // Make Folder told the user F and H went (noLongerFolder); no put-back was refused for groups that changed.
        #expect(world.appState.layoutFeedback.refusal?.title != GroupFolders.groupsChangedRefusal.title)
    }

    @Test("A Folder on that would end H while H's Ungroup waits for its answer is refused, not joined; the Ungroup lands")
    func joinedWait() async throws {
        let setup = try setUp(World())
        let world = setup.world
        try world.lock(answering: Array(repeating: .granted, count: 4))
        UngroupUndo.ungroup(.user(setup.other), name: "Duo", manager: world.groups, undoManager: world.undoManager)
        folderOn(setup)
        await world.settle { world.groups.groupSet.group(id: setup.other) == nil }
        await world.settle()
        #expect(world.groups.groupSet.group(id: setup.other) == nil, "the Ungroup landed")
        // One transaction ends folders only by its own answer (02#10), so the limit this pinned is gone.
        #expect(!world.isFolder(setup.target))
        #expect(world.groups.groupSet.group(id: setup.target)?.memberIdentifiers == [Self.appleTwo, Self.zulu].map(\.uniqueIdentifier))
        #expect(world.section(Self.appleTwo) == .visible && world.section(Self.zulu) == .visible)
    }

    @Test("Pin: a Folder on that dissolved nothing undoes as before #360")
    func dissolvedNothing() throws {
        let world = try World()
        world.run([Self.alpha, Self.zulu])
        world.place(.visible, Self.alpha, Self.zulu)
        let id = try world.group([Self.alpha, Self.zulu])
        let groups = world.groups.snapshot()
        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.setFolder(
            true, for: .user(id), members: [Self.alpha, Self.zulu], name: "Duo",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
        world.undoManager.endUndoGrouping()
        try #require(world.isFolder(id))

        world.undoManager.undo()
        #expect(!world.isFolder(id))
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.zulu) == .visible)
    }
}
