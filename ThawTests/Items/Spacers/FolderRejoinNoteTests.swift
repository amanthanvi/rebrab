//
//  FolderRejoinNoteTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #364: a member that leaves folder G and joins it again with Add to starts a new membership, so G's note from the
/// earlier one is forgotten and the join notes it afresh. An undo or redo that puts a member back continues its
/// membership and keeps its note, and a note carried from another folder (#337) still wins. Forgotten, never dropped:
/// G keeps its entry. Unless a test says otherwise, G = {A, X, Y} is a folder made from Visible, so its note for A is
/// {Visible, Hidden}. Every join goes through Layout's Add to and every removal through its Remove from Group: the
/// world's own `join` is unrouted.
@MainActor
@Suite("A rejoined folder member's note", .serialized, .scratchDefaults, .barReadable, .timeLimit(.minutes(1)))
struct FolderRejoinNoteTests {
    /// Where an apply's before-apply backups go in these tests (PRF-019).
    static let applyBackups = FileManager.default.temporaryDirectory.appending(path: "FolderRejoinNoteTests-backups", directoryHint: .isDirectory)

    private typealias World = FolderRestoreWorld
    private typealias Note = FolderPriorSections.Note

    private static let alpha = World.item("Alpha", "A")
    private static let bravo = World.item("Bravo", "B")
    private static let charlie = World.item("Charlie", "C")
    private static let xray = World.item("Xray", "X")
    private static let yankee = World.item("Yankee", "Y")
    private static let zulu = World.item("Zulu", "Z")
    private static let whiskey = World.item("Whiskey", "W")
    private static let apple = World.item("Apple", "A1")
    private static let appleTwo = World.item("Apple", "A2")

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

    /// The base: G = {A, X, Y}, A from aBefore, X and Y from Visible.
    private func base(_ world: World, aBefore: MenuBarSectionName = .visible) throws -> UUID {
        world.place(aBefore, Self.alpha)
        world.place(.visible, Self.xray, Self.yankee)
        let id = try world.group([Self.alpha, Self.xray, Self.yankee])
        world.folder(id, true)
        try #require(world.section(Self.alpha) == .hidden)
        return id
    }

    /// Layout's Add to, as the selection, the item menu, the item editor and the Groups tab's drop run it.
    private func add(_ world: World, _ items: [MenuBarItem], to target: UUID, in section: [MenuBarItem]) throws {
        let grouping = LayoutSelectionGrouping(items: items, sectionItems: section, manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
        let resolved = try #require(grouping.joinableGroups.first { $0.origin == .user(target) })
        grouping.add(to: resolved)
    }

    /// Layout's Remove from Group, as the item menu runs it.
    private func remove(_ world: World, _ item: MenuBarItem) {
        LayoutEditUndo.editGroups("Remove from Group", manager: world.groups, undoManager: world.undoManager, taking: [item.uniqueIdentifier]) {
            $0.removeMember(item)
        }
    }

    private func note(_ world: World, _ id: UUID, _ item: MenuBarItem) -> Note? {
        world.notes(id)?[item.canonicalIdentifier]
    }

    // MARK: The rejoin

    @Test("The issue's case: removed, then added again, A gets a fresh note, and Folder off leaves it in Hidden")
    func rejoin() throws {
        let world = try World()
        world.run([Self.alpha, Self.xray, Self.yankee])
        let id = try base(world)
        remove(world, Self.alpha)
        try #require(note(world, id, Self.alpha) == Note(before: .visible, placed: .hidden), "a removal keeps the note")

        try add(world, [Self.alpha], to: id, in: [Self.alpha, Self.xray, Self.yankee])
        #expect(note(world, id, Self.alpha) == Note(before: .hidden, placed: .hidden))
        world.folder(id, false)
        #expect(world.section(Self.alpha) == .hidden, "where the user had it at the rejoin")
        #expect(world.section(Self.xray) == .visible)
        #expect(world.section(Self.yankee) == .visible)
    }

    @Test("Moved out and back between the removal and the Add (Hidden, Visible, Hidden): still a fresh note")
    func rejoinAfterOutAndBack() throws {
        let world = try World()
        world.run([Self.alpha, Self.xray, Self.yankee])
        let id = try base(world)
        remove(world, Self.alpha)
        world.place(.visible, Self.alpha)
        world.place(.hidden, Self.alpha)

        try add(world, [Self.alpha], to: id, in: [Self.alpha, Self.xray, Self.yankee])
        #expect(note(world, id, Self.alpha) == Note(before: .hidden, placed: .hidden))
        world.folder(id, false)
        #expect(world.section(Self.alpha) == .hidden, "the stale note would have sent it to Visible")
    }

    @Test("The undo of Remove from Group continues the membership: the note stays, and Folder off sends A to Visible")
    func undoOfRemovalKeepsTheNote() throws {
        let world = try World()
        world.run([Self.alpha, Self.xray, Self.yankee])
        let id = try base(world)
        remove(world, Self.alpha)
        world.undoManager.undo()
        try #require(world.groups.groupSet.group(id: id)?.contains(Self.alpha.uniqueIdentifier) == true)

        #expect(note(world, id, Self.alpha) == Note(before: .visible, placed: .hidden))
        world.folder(id, false)
        #expect(world.section(Self.alpha) == .visible)
    }

    // MARK: The carry

    @Test("A note carried from folder F wins over the fresh and the stale ones", arguments: [false, true])
    func carryWins(dissolvingF: Bool) async throws {
        let world = try World()
        world.run([Self.alpha, Self.xray, Self.yankee, Self.zulu, Self.whiskey])
        let id = try base(world, aBefore: .alwaysHidden)
        try #require(note(world, id, Self.alpha) == Note(before: .alwaysHidden, placed: .hidden))
        remove(world, Self.alpha)
        world.place(.visible, Self.alpha)
        // F = {A, Z, W} keeps members when A goes (route's direct branch); F = {A, Z} dissolves (grant).
        let source = try folder(world, dissolvingF ? [Self.alpha, Self.zulu] : [Self.alpha, Self.zulu, Self.whiskey])
        try #require(note(world, source, Self.alpha) == Note(before: .visible, placed: .hidden))
        if dissolvingF {
            try world.lock(answering: [.granted])
        }

        try add(world, [Self.alpha], to: id, in: [Self.alpha, Self.xray, Self.yankee, Self.zulu, Self.whiskey])
        await world.settle { world.groups.groupSet.group(id: id)?.contains(Self.alpha.uniqueIdentifier) == true }
        await world.settle()
        #expect(world.isFolder(source) == !dissolvingF)
        #expect(note(world, id, Self.alpha) == Note(before: .visible, placed: .hidden), "carried, not fresh {Hidden, Hidden} or stale {Always Hidden, Hidden}")
    }

    @Test("A member from F that moved since F placed it carries nothing, and its stale note in G is still replaced")
    func carryWroteNothing() throws {
        let world = try World()
        world.run([Self.alpha, Self.xray, Self.yankee, Self.zulu, Self.whiskey])
        let id = try base(world)
        remove(world, Self.alpha)
        world.place(.visible, Self.zulu, Self.whiskey)
        let source = try world.group([Self.alpha, Self.zulu, Self.whiskey])
        world.folder(source, true)
        try #require(note(world, source, Self.alpha) == Note(before: .hidden, placed: .hidden))
        // The user moves A, and G's other members, to Always Hidden: A is no longer where F placed it.
        world.place(.alwaysHidden, Self.alpha, Self.xray, Self.yankee)

        try add(world, [Self.alpha], to: id, in: [Self.alpha, Self.xray, Self.yankee])
        #expect(world.isFolder(source), "F keeps Z and W")
        #expect(note(world, id, Self.alpha) == Note(before: .alwaysHidden, placed: .alwaysHidden))
        world.folder(id, false)
        #expect(world.section(Self.alpha) == .alwaysHidden)
    }

    // MARK: Under the lock, and joined waits

    /// G = {A2, X, Y} from Visible with A2 removed (its stale note {Visible, Hidden} kept); then H = {A1, C}, a folder
    /// from Visible. Hidden is locked, with the dialog held until released.
    private func lockedSiblingSetup(_ world: World) throws -> (target: UUID, other: UUID) {
        world.run([Self.appleTwo, Self.xray, Self.yankee])
        let target = try folder(world, [Self.appleTwo, Self.xray, Self.yankee])
        remove(world, Self.appleTwo)
        try #require(note(world, target, Self.appleTwo) == Note(before: .visible, placed: .hidden))
        world.run([Self.apple, Self.appleTwo, Self.xray, Self.yankee, Self.charlie])
        let other = try folder(world, [Self.apple, Self.charlie])
        try world.lock(answering: [])
        world.script.holdsDialog = true
        return (target, other)
    }

    private static let lockedSection = [apple, appleTwo, xray, yankee, charlie]

    @Test("A rejoin whose app sibling dissolves folder H under the lock: the note is replaced only once granted; a cancel changes nothing", arguments: [true, false])
    func rejoinUnderTheLock(granted: Bool) async throws {
        let world = try World()
        let (target, other) = try lockedSiblingSetup(world)

        try add(world, [Self.appleTwo], to: target, in: Self.lockedSection)
        await world.settle { world.script.asked >= 1 }
        try #require(world.script.asked == 1, "taking A1 dissolves H, which asks")
        #expect(note(world, target, Self.appleTwo) == Note(before: .visible, placed: .hidden), "nothing changes while it asks")

        world.script.release(granted ? .granted : .dismissed)
        await world.settle { !granted || !world.isFolder(other) }
        await world.settle()
        if granted {
            #expect(note(world, target, Self.appleTwo) == Note(before: .hidden, placed: .hidden))
            #expect(note(world, target, Self.apple) == Note(before: .visible, placed: .hidden), "A1's note is carried from H")
        } else {
            #expect(world.isFolder(other))
            #expect(note(world, target, Self.appleTwo) == Note(before: .visible, placed: .hidden))
        }
    }

    @Test("An Add that would end a folder whose Ungroup waits for its answer is refused, its stale note kept; the Ungroup lands")
    func addJoinsAnUngroupsWait() async throws {
        let world = try World()
        let (target, other) = try lockedSiblingSetup(world)
        UngroupUndo.ungroup(.user(other), name: "Duo", manager: world.groups, undoManager: world.undoManager)
        await world.settle { world.script.asked >= 1 }

        try add(world, [Self.appleTwo], to: target, in: Self.lockedSection)
        await world.settle()
        try #require(world.script.asked == 1, "one dialog answers both")
        world.script.release(.granted)
        await world.settle { world.groups.groupSet.group(id: other) == nil }
        await world.settle()
        #expect(world.groups.groupSet.group(id: other) == nil, "the Ungroup landed")
        // One transaction ends folders only by its own answer, so it isn't joined to another's wait (02#10).
        #expect(world.groups.groupSet.group(id: target)?.contains(Self.appleTwo.uniqueIdentifier) == false)
        #expect(note(world, target, Self.appleTwo) == Note(before: .visible, placed: .hidden), "nothing written")
    }

    /// No UI path builds this shape: an undo's restore that drops the same folder an Add to is waiting to dissolve needs
    /// that folder's group to be gone from the groups the undo puts back, which Layout's edits don't arrange while a
    /// dissolve waits. So it's tested at the seam the restores use, `routing` with its default flag.
    @Test("Each request in a dissolve wait keeps its own flag: only the joining one's stale note goes", arguments: [true, false])
    func eachRequestKeepsItsFlag(joiningFirst: Bool) async throws {
        let world = try World()
        let pea = World.item("Papa", "P"), queue = World.item("Quebec", "Q")
        let one = World.item("Hotel", "H1"), two = World.item("India", "H2")
        world.run([pea, queue, one, two, Self.xray, Self.yankee, Self.zulu, Self.whiskey])
        let first = try folder(world, [pea, Self.xray, Self.yankee])
        let second = try folder(world, [queue, Self.zulu, Self.whiskey])
        remove(world, pea)
        remove(world, queue)
        let other = try folder(world, [one, two])
        let stalePea = note(world, first, pea), staleQueue = note(world, second, queue)
        try #require(stalePea != nil && staleQueue != nil)
        try world.lock(answering: [])
        world.script.holdsDialog = true

        // Each edit takes one of H's two members, so each would dissolve H.
        let joining: GroupEdit = { manager in
            manager.add(pea, to: first)
            manager.add(one, to: first)
        }
        let restoring: GroupEdit = { manager in
            manager.add(queue, to: second)
            manager.add(two, to: second)
        }
        if joiningFirst {
            world.groups.routing(joining, joining: true)
            world.groups.routing(restoring)
        } else {
            world.groups.routing(restoring)
            world.groups.routing(joining, joining: true)
        }
        await world.settle { world.script.asked >= 1 }
        #expect(world.script.asked == 1, "the second joined the first's wait")
        world.script.release(.granted)
        await world.settle { world.groups.groupSet.group(id: other) == nil }
        await world.settle()

        #expect(world.groups.groupSet.group(id: first)?.contains(pea.uniqueIdentifier) == true)
        #expect(world.groups.groupSet.group(id: second)?.contains(queue.uniqueIdentifier) == true)
        #expect(note(world, first, pea) == nil, "the joining request's stale note went; nothing here notes it afresh")
        #expect(note(world, second, queue) == staleQueue, "the other request's note stays")
        #expect(world.notes(first) != nil)
    }

    // MARK: The entry

    @Test("A forget that empties the entry keeps it: Folder off leaves members with no note in Hidden")
    func emptiedEntryStays() throws {
        let world = try World()
        let pea = World.item("Papa", "P"), queue = World.item("Quebec", "Q")
        world.run([Self.alpha, Self.bravo, pea, queue])
        let id = try folder(world, [Self.alpha, Self.bravo])
        // P and Q join with no note, as after a profile or before notes were kept.
        world.place(.hidden, pea, queue)
        world.groups.add(pea, to: id)
        world.groups.add(queue, to: id)
        remove(world, Self.alpha)
        remove(world, Self.bravo)
        try #require(Set(world.notes(id).map { Array($0.keys) } ?? []) == [Self.alpha.canonicalIdentifier, Self.bravo.canonicalIdentifier])

        try add(world, [Self.alpha, Self.bravo], to: id, in: [Self.alpha, Self.bravo, pea, queue])
        #expect(world.notes(id) == [
            Self.alpha.canonicalIdentifier: Note(before: .hidden, placed: .hidden),
            Self.bravo.canonicalIdentifier: Note(before: .hidden, placed: .hidden),
        ])
        world.folder(id, false)
        for item in [Self.alpha, Self.bravo, pea, queue] {
            #expect(world.section(item) == .hidden, "\(item.displayName) stays: no member is sent to Visible")
        }
    }

    @Test("Routed twin of joinedSiblingsGoBack: a current member's note isn't replaced when its app's item joins")
    func currentMemberKeepsItsNote() throws {
        let world = try World()
        let xray = World.item("Xray", "X1")
        world.run([xray, Self.bravo])
        world.place(.visible, xray)
        world.place(.hidden, Self.bravo)
        let id = try world.group([xray, Self.bravo])
        world.folder(id, true)

        let joining = World.item("Xray", "J"), inAlwaysHidden = World.item("Xray", "S1"), inVisible = World.item("Xray", "S2")
        world.run([xray, Self.bravo, joining, inAlwaysHidden, inVisible])
        world.place(.hidden, joining)
        world.place(.alwaysHidden, inAlwaysHidden)
        world.place(.visible, inVisible)
        try add(world, [joining], to: id, in: [xray, Self.bravo, joining])
        #expect(world.section(inAlwaysHidden) == .hidden)
        #expect(world.section(inVisible) == .hidden)
        #expect(note(world, id, xray) == Note(before: .visible, placed: .hidden), "the first note wins")

        world.folder(id, false)
        #expect(world.section(xray) == .visible)
        #expect(world.section(Self.bravo) == .hidden)
        #expect(world.section(joining) == .hidden)
        #expect(world.section(inAlwaysHidden) == .alwaysHidden)
        #expect(world.section(inVisible) == .visible)
    }

    // MARK: A profile with no item order

    @Test("A profile with no item order that puts a removed member back: its stale note is forgotten first, the entry kept")
    func profileWithNoItemOrder() async throws {
        let world = try World()
        world.run([Self.alpha, Self.xray, Self.yankee])
        let id = try base(world)
        let profiles = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let manager = ProfileManager(profilesDirectory: profiles)
        var profile = try manager.loadProfile(id: manager.saveProfile(name: "Work", from: world.appState))
        profile.menuBarLayout.itemGroups = world.groups.snapshot()
        profile.menuBarLayout.itemOrder = [:]
        remove(world, Self.alpha)

        let task: Task<ProfileApplyResult, Never> = try ProfileManager.$spacingApplyForTesting.withValue({
            MenuBarItemSpacingManager.ApplyOutcome(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: [])
        }) {
            _ = ProfileApplication.$testInput.withValue(.admitting(backupsIn: Self.applyBackups)) {
                manager.applyProfile(profile, to: world.appState, relaunchesApps: false)
            }
            return try #require(manager.layoutTask)
        }
        _ = await task.value
        await world.settle()

        #expect(world.groups.groupSet.group(id: id)?.contains(Self.alpha.uniqueIdentifier) == true, "the profile put A back")
        #expect(note(world, id, Self.alpha) == nil)
        #expect(note(world, id, Self.xray) == Note(before: .visible, placed: .hidden))
        world.folder(id, false)
        #expect(world.section(Self.alpha) == .hidden)
        #expect(world.section(Self.xray) == .visible)
    }

    // MARK: The documented limit

    @Test("Pin: Remove, Add, undo the Add, undo the Remove keeps the fresh note; Folder off leaves A where it is", arguments: [MenuBarSectionName.alwaysHidden, .visible])
    func lossyChain(aBefore: MenuBarSectionName) throws {
        let world = try World()
        world.run([Self.alpha, Self.xray, Self.yankee])
        let id = try base(world, aBefore: aBefore)
        remove(world, Self.alpha)
        try add(world, [Self.alpha], to: id, in: [Self.alpha, Self.xray, Self.yankee])
        world.undoManager.undo()
        try #require(world.groups.groupSet.group(id: id)?.contains(Self.alpha.uniqueIdentifier) == false)
        world.undoManager.undo()
        try #require(world.groups.groupSet.group(id: id)?.contains(Self.alpha.uniqueIdentifier) == true)

        #expect(note(world, id, Self.alpha) == Note(before: .hidden, placed: .hidden), "the record from before the first membership is lost")
        world.folder(id, false)
        #expect(world.section(Self.alpha) == .hidden, "less concealed than its record for Always Hidden, more for Visible; never revealed")
    }
}
