//
//  FolderCarryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #337: a member Add to takes from folder F into a folder G keeps where it was before F, so G's Folder off puts it back
/// there. Only into a group that's already a folder, replacing G's note, while the member is still where F placed it;
/// never through a Folder on or Make Folder, whose undo would then reveal it. Unless a test says otherwise, F's members
/// were in Visible before F, and G's are X and Y.
@MainActor
@Suite("Folder notes carried between folders", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct FolderCarryTests {
    private typealias World = FolderRestoreWorld
    private typealias Note = FolderPriorSections.Note

    private static let alpha = World.item("Alpha", "A")
    private static let bravo = World.item("Bravo", "B")
    private static let charlie = World.item("Charlie", "C")
    private static let xray = World.item("Xray", "X")
    private static let yankee = World.item("Yankee", "Y")

    /// items, from before, made a folder: in Hidden now.
    private func folder(_ world: World, _ items: [MenuBarItem], before: MenuBarSectionName = .visible) throws -> UUID {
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

    /// Layout's Add to, as the selection, the item menu and the item editor run it.
    private func add(_ world: World, _ items: [MenuBarItem], to target: UUID, in section: [MenuBarItem]) throws {
        let grouping = LayoutSelectionGrouping(items: items, sectionItems: section, manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
        let resolved = try #require(grouping.joinableGroups.first { $0.origin == .user(target) })
        grouping.add(to: resolved)
    }

    private func note(_ world: World, _ id: UUID, _ item: MenuBarItem) -> Note? {
        world.notes(id)?[item.canonicalIdentifier]
    }

    @Test("The issue's case: F dissolves, B goes back, and G's Folder off puts A where it was before F")
    func issueCase() throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        let source = try folder(world, [Self.alpha, Self.bravo])
        let target = try folder(world, [Self.xray, Self.yankee])

        try add(world, [Self.alpha], to: target, in: [Self.alpha, Self.bravo, Self.xray, Self.yankee])
        #expect(!world.isFolder(source))
        #expect(world.section(Self.bravo) == .visible)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(note(world, target, Self.alpha) == Note(before: .visible, placed: .hidden))

        world.folder(target, false)
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.xray) == .visible)
    }

    @Test("F keeps two members: A carries F's before, and F's Folder off moves only B and C")
    func sourceSurvives() throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.charlie, Self.xray, Self.yankee])
        let source = try folder(world, [Self.alpha, Self.bravo, Self.charlie])
        let target = try folder(world, [Self.xray, Self.yankee])

        try add(world, [Self.alpha], to: target, in: [Self.alpha, Self.bravo, Self.charlie, Self.xray, Self.yankee])
        try #require(world.isFolder(source))
        #expect(note(world, target, Self.alpha) == Note(before: .visible, placed: .hidden))

        world.folder(source, false)
        #expect(world.section(Self.bravo) == .visible)
        #expect(world.section(Self.charlie) == .visible)
        #expect(world.section(Self.alpha) == .hidden, "no longer F's member, F's Folder off leaves it")

        world.folder(target, false)
        #expect(world.section(Self.alpha) == .visible)
    }

    @Test("Undo of Add to puts A back in F with F's note as it was, so F's Folder off still sends it to Visible")
    func undoKeepsTheSourceNote() async throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.charlie, Self.xray, Self.yankee])
        let source = try folder(world, [Self.alpha, Self.bravo, Self.charlie])
        let target = try folder(world, [Self.xray, Self.yankee])
        let groups = world.groups.snapshot()

        try add(world, [Self.alpha], to: target, in: [Self.alpha, Self.bravo, Self.charlie, Self.xray, Self.yankee])
        world.undoManager.undo()
        await world.settle { world.groups.snapshot() == groups }
        #expect(world.groups.snapshot() == groups)
        #expect(note(world, source, Self.alpha) == Note(before: .visible, placed: .hidden))

        world.undoManager.redo()
        await world.settle { world.groups.groupSet.group(id: target)?.contains(Self.alpha.uniqueIdentifier) == true }
        #expect(note(world, target, Self.alpha) == Note(before: .visible, placed: .hidden), "the redo carries again")

        world.undoManager.undo()
        await world.settle { world.groups.snapshot() == groups }
        world.folder(source, false)
        #expect(world.section(Self.alpha) == .visible)
        #expect(world.section(Self.bravo) == .visible)
    }

    @Test("A stale note G kept for A is replaced by F's, so G's Folder off leaves A where the user last had it")
    func staleNoteReplaced() throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        let target = try folder(world, [Self.xray, Self.yankee])
        // Left from an earlier time A was G's member: G never drops a leaving member's note.
        world.folders.priorSections.note([(Self.alpha.canonicalIdentifier, Note(before: .visible, placed: .hidden))], in: target)
        world.place(.hidden, Self.alpha)
        world.place(.visible, Self.bravo)
        let source = try world.group([Self.alpha, Self.bravo])
        world.folder(source, true)
        try #require(note(world, source, Self.alpha) == Note(before: .hidden, placed: .hidden))

        try add(world, [Self.alpha], to: target, in: [Self.alpha, Self.bravo, Self.xray, Self.yankee])
        #expect(note(world, target, Self.alpha) == Note(before: .hidden, placed: .hidden))
        world.folder(target, false)
        #expect(world.section(Self.alpha) == .hidden)
    }

    @Test("The Groups tab's drop carries as Add to does")
    func groupsTabDrop() throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        _ = try folder(world, [Self.alpha, Self.bravo])
        let target = try folder(world, [Self.xray, Self.yankee])
        let group = try #require(world.groups.groupSet.group(id: target))

        let outcome = LayoutGroupNavigation.add(
            [Self.alpha.uniqueIdentifier], to: group, manager: world.groups, undoManager: world.undoManager, folders: world.folders,
            sectionItems: { $0 == .hidden ? [Self.alpha, Self.bravo, Self.xray, Self.yankee] : [] }
        ) { _ in /* Lands at once: nothing is locked. */ }
        try #require(outcome == .added)
        #expect(note(world, target, Self.alpha) == Note(before: .visible, placed: .hidden))
        world.folder(target, false)
        #expect(world.section(Self.alpha) == .visible)
    }

    @Test("A moved since F placed it carries nothing: G notes it where it is")
    func movedSinceCarriesNothing() throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        _ = try folder(world, [Self.alpha, Self.bravo])
        let target = try folder(world, [Self.xray, Self.yankee])
        world.place(.alwaysHidden, Self.alpha)

        try add(world, [Self.alpha], to: target, in: [Self.alpha, Self.bravo, Self.xray, Self.yankee])
        #expect(note(world, target, Self.alpha)?.before == .alwaysHidden)
        world.folder(target, false)
        #expect(world.section(Self.alpha) == .alwaysHidden)
    }

    @Test("Known limit, out and back: A moved out of F's section and back still carries F's before")
    func outAndBackCarries() throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        _ = try folder(world, [Self.alpha, Self.bravo])
        let target = try folder(world, [Self.xray, Self.yankee])
        world.place(.visible, Self.alpha)
        world.place(.hidden, Self.alpha)

        try add(world, [Self.alpha], to: target, in: [Self.alpha, Self.bravo, Self.xray, Self.yankee])
        #expect(note(world, target, Self.alpha) == Note(before: .visible, placed: .hidden))
    }

    @Test("Make Folder taking A from F carries nothing, and its undo leaves A in Hidden as F's member")
    func makeFolderCarriesNothing() async throws {
        let world = try World()
        let delta = World.item("Delta", "D")
        world.run([Self.alpha, Self.bravo, delta])
        let source = try folder(world, [Self.alpha, Self.bravo])
        world.place(.hidden, delta)

        LayoutSelectionGrouping(items: [Self.alpha, delta], sectionItems: [Self.alpha, Self.bravo, delta], manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
            .makeFolder(folders: world.folders)
        let made = try #require(world.groups.groupSet.group(containing: delta.uniqueIdentifier)?.id)
        try #require(world.isFolder(made))
        #expect(note(world, made, Self.alpha) == Note(before: .hidden, placed: .hidden))

        world.undoManager.undo()
        await world.settle { world.isFolder(source) }
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.groups.groupSet.group(id: source)?.contains(Self.alpha.uniqueIdentifier) == true)
        #expect(note(world, source, Self.alpha) == Note(before: .visible, placed: .hidden))
    }

    @Test("G's Folder on taking A as an app sibling from F carries nothing, and its undo leaves A in Hidden in F's group")
    func folderOnCarriesNothing() async throws {
        let world = try World()
        let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2"), zulu = World.item("Zulu", "Z")
        world.run([apple, Self.bravo, zulu])
        let source = try folder(world, [apple, Self.bravo])
        world.run([apple, appleTwo, Self.bravo, zulu])
        world.place(.visible, appleTwo, zulu)
        let target = try world.group([appleTwo, zulu])

        world.undoManager.beginUndoGrouping()
        LayoutEditUndo.setFolder(
            true, for: .user(target), members: [appleTwo, zulu], name: "Duo",
            manager: world.groups, folders: world.folders, undoManager: world.undoManager
        )
        world.undoManager.endUndoGrouping()
        try #require(!world.isFolder(source))
        try #require(world.isFolder(target))
        #expect(note(world, target, apple) == Note(before: .hidden, placed: .hidden))

        world.undoManager.undo()
        await world.settle { !world.isFolder(target) }
        await world.settle { world.groups.groupSet.group(id: source) != nil }
        #expect(world.section(apple) == .hidden, "nothing the user didn't ask for is revealed")
        #expect(world.groups.groupSet.group(id: source)?.contains(apple.uniqueIdentifier) == true)
    }

    @Test("A cancelled dissolve carries nothing: G's notes don't change")
    func cancelCarriesNothing() async throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        let source = try folder(world, [Self.alpha, Self.bravo])
        let target = try folder(world, [Self.xray, Self.yankee])
        let notes = world.notes(target)
        try world.lock(answering: [.dismissed])

        try add(world, [Self.alpha], to: target, in: [Self.alpha, Self.bravo, Self.xray, Self.yankee])
        await world.settle { world.script.asked >= 1 }
        await world.settle()
        #expect(world.isFolder(source))
        #expect(world.notes(target) == notes)
    }

    @Test("Under the lock, the carry waits for Touch ID and lands with the edit")
    func carriesAfterTouchID() async throws {
        let world = try World()
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        let source = try folder(world, [Self.alpha, Self.bravo])
        let target = try folder(world, [Self.xray, Self.yankee])
        try world.lock(answering: [.granted, .granted])

        try add(world, [Self.alpha], to: target, in: [Self.alpha, Self.bravo, Self.xray, Self.yankee])
        await world.settle { !world.isFolder(source) }
        #expect(note(world, target, Self.alpha) == Note(before: .visible, placed: .hidden))
    }

    @Test("Make Folder whose grouping dissolves F and whose Folder on dissolves H, then undo: both are folders again")
    func makeFolderSecondDissolveUndo() async throws {
        let world = try World()
        let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2")
        world.run([Self.alpha, Self.bravo, apple, Self.charlie])
        let first = try folder(world, [Self.alpha, Self.bravo])
        let second = try folder(world, [apple, Self.charlie])
        let style = GroupFolders.Style(symbol: "star")
        world.folders.setStyle(style, for: second)
        let notes = world.notes(second)
        world.run([Self.alpha, Self.bravo, apple, appleTwo, Self.charlie])
        world.place(.hidden, appleTwo)
        let groups = world.groups.snapshot()

        let section = [Self.alpha, Self.bravo, apple, appleTwo, Self.charlie]
        LayoutSelectionGrouping(items: [Self.alpha, appleTwo], sectionItems: section, manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
            .makeFolder(folders: world.folders)
        let made = try #require(world.groups.groupSet.group(containing: appleTwo.uniqueIdentifier)?.id)
        try #require(world.isFolder(made))
        try #require(!world.isFolder(first))
        try #require(!world.isFolder(second), "its Folder on took H's app item, so H dissolved too")
        try #require(world.section(Self.charlie) == .visible, "H's dissolve put C back")

        world.undoManager.undo()
        await world.settle { world.isFolder(first) }
        await world.settle()
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(first))
        #expect(world.isFolder(second), "the second dissolve's folder comes back on undo too (#360)")
        #expect(world.notes(second) == notes)
        #expect(world.folders.style(for: second) == style)
        #expect(world.section(Self.charlie) == .hidden, "C is back where H had it")
        #expect(!world.isFolder(made))
    }
}

/// The carry's rule, as a pure function.
@Suite("Folder notes carry rule")
struct FolderCarryRuleTests {
    private typealias Note = FolderPriorSections.Note
    private static let from = UUID(), into = UUID()

    private func carried(
        holder: UUID? = from,
        entry: FolderPriorSections.Entry? = ["a": Note(before: .visible, placed: .hidden)],
        now: MenuBarSectionName = .hidden
    ) -> [String: Note] {
        let pairs = FolderPriorSections.carried(
            members: ["a"], into: Self.into, holder: { _ in holder }, entries: { $0 == Self.from ? entry : nil }, current: { _ in now }
        )
        return Dictionary(pairs.map { ($0.key, $0.note) }) { first, _ in first }
    }

    @Test("A member from a folder that noted it, still where it was placed, carries that folder's before")
    func carries() {
        #expect(carried() == ["a": Note(before: .visible, placed: .hidden)])
    }

    @Test("Nothing is carried without a holder, from the folder itself, from a group that wasn't a folder, or without a note")
    func nothingWithoutASource() {
        #expect(carried(holder: nil).isEmpty)
        #expect(carried(holder: Self.into).isEmpty)
        #expect(carried(holder: UUID()).isEmpty, "a group that wasn't a folder has no notes")
        #expect(carried(entry: [:]).isEmpty, "a folder made before notes were kept, or one that didn't note it")
    }

    @Test("A member no longer where its folder placed it carries nothing")
    func placedMismatch() {
        #expect(carried(now: .alwaysHidden).isEmpty)
        #expect(carried(now: .visible).isEmpty)
    }

    @Test("Overwrite replaces a folder's note, and a folder with no entry gets none")
    func overwriteReplaces() {
        var sections = FolderPriorSections()
        sections.begin(Self.into)
        sections.note([("a", Note(before: .visible, placed: .hidden))], in: Self.into)
        sections.overwrite([("a", Note(before: .hidden, placed: .hidden))], in: Self.into)
        #expect(sections.entry(for: Self.into)?["a"] == Note(before: .hidden, placed: .hidden))
        sections.overwrite([("a", Note(before: .hidden, placed: .hidden))], in: Self.from)
        #expect(sections.entry(for: Self.from) == nil)
    }
}
