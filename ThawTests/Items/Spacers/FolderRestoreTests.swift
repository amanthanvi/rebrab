//
//  FolderRestoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #291: turning a group's Folder off puts each member back in the section it was in before the folder, through the
/// real section controller's record. The restore lands before setFolder returns when nothing is locked, so the record
/// is read right after it.
@MainActor
@Suite("Folder restore", .serialized, .scratchDefaults)
struct FolderRestoreTests {
    private typealias World = FolderRestoreWorld
    private typealias Note = FolderPriorSections.Note

    @Test("#291: members in Hidden before the folder are in Hidden after it, and the folder's notes go")
    func hiddenStaysHidden() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.hidden, alpha, gamma)
        let id = try world.group([alpha, gamma])

        world.folder(id, true)
        #expect(world.isFolder(id))
        #expect(world.notes(id) == [alpha.canonicalIdentifier: Note(before: .hidden, placed: .hidden), gamma.canonicalIdentifier: Note(before: .hidden, placed: .hidden)])

        world.folder(id, false)
        #expect(!world.isFolder(id))
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(gamma) == .hidden)
        #expect(world.notes(id) == nil)
    }

    /// A regression guard: today's Visible result for members that were in Visible.
    @Test("Members in Visible before the folder are in Visible after it")
    func visibleBackToVisible() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha, gamma)
        let id = try world.group([alpha, gamma])

        world.folder(id, true)
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(gamma) == .hidden)
        let refreshesBefore = world.refreshes
        world.folder(id, false)
        #expect(world.section(alpha) == .visible)
        #expect(world.section(gamma) == .visible)
        #expect(world.refreshes == refreshesBefore + 1, "one cache pass after the restore")
    }

    @Test("Mixed: a member from Visible and one from Hidden go back to Visible and Hidden")
    func mixedSections() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, gamma])

        world.folder(id, true)
        world.folder(id, false)
        #expect(world.section(alpha) == .visible)
        #expect(world.section(gamma) == .hidden)
    }

    @Test("An app's other item taken in at Folder on goes back to its own section")
    func appSiblingGoesBack() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), sibling = World.item("Alpha", "A2"), gamma = World.item("Gamma", "C")
        world.run([alpha, sibling, gamma])
        world.place(.visible, alpha)
        world.place(.alwaysHidden, sibling)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, gamma])

        world.folder(id, true)
        #expect(world.section(sibling) == .hidden)
        #expect(world.notes(id)?[sibling.canonicalIdentifier] == Note(before: .alwaysHidden, placed: .hidden))
        world.folder(id, false)
        #expect(world.section(alpha) == .visible)
        #expect(world.section(sibling) == .alwaysHidden)
        #expect(world.section(gamma) == .hidden)
    }

    /// Joining from the folder's own section, Hidden, with one of the app's items in Always Hidden and one in Visible.
    /// The app's member was noted outside Hidden at Folder on, so noting it again would change where it goes.
    @Test("Items taken in when one joins the folder go back to where they were before they joined")
    func joinedSiblingsGoBack() throws {
        let world = try World()
        let xray = World.item("Xray", "X1"), bravo = World.item("Bravo", "B")
        world.run([xray, bravo])
        world.place(.visible, xray)
        world.place(.hidden, bravo)
        let id = try world.group([xray, bravo])
        world.folder(id, true)

        let joining = World.item("Xray", "J"), inAlwaysHidden = World.item("Xray", "S1"), inVisible = World.item("Xray", "S2")
        world.run([xray, bravo, joining, inAlwaysHidden, inVisible])
        world.place(.hidden, joining)
        world.place(.alwaysHidden, inAlwaysHidden)
        world.place(.visible, inVisible)
        world.join(joining, to: id)
        #expect(world.section(inAlwaysHidden) == .hidden)
        #expect(world.section(inVisible) == .hidden)
        #expect(world.notes(id)?[xray.canonicalIdentifier] == Note(before: .visible, placed: .hidden), "the first note wins")

        world.folder(id, false)
        #expect(world.section(xray) == .visible)
        #expect(world.section(bravo) == .hidden)
        #expect(world.section(joining) == .hidden)
        #expect(world.section(inAlwaysHidden) == .alwaysHidden)
        #expect(world.section(inVisible) == .visible)
    }

    @Test("A member moved elsewhere while the folder was on stays where it was put")
    func laterMoveWins() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.alwaysHidden, alpha)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)

        world.place(.visible, alpha)
        world.folder(id, false)
        #expect(world.section(alpha) == .visible)
        #expect(world.section(gamma) == .hidden)
        #expect(world.notes(id) == nil)
    }

    @Test("A member moved to Always Hidden while the folder was on stays there")
    func movedToAlwaysHiddenStays() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)

        world.place(.alwaysHidden, alpha)
        world.folder(id, false)
        #expect(world.section(alpha) == .alwaysHidden)
        #expect(world.section(gamma) == .visible)
    }

    /// The rule as stated: still where the folder put it, whichever edit last put it there.
    @Test("A member moved out of Hidden and back while the folder was on is put back")
    func outAndBack() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.alwaysHidden, alpha)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)

        world.place(.visible, alpha)
        world.place(.hidden, alpha)
        world.folder(id, false)
        #expect(world.section(alpha) == .alwaysHidden)
    }

    @Test("A member whose app isn't running at Folder off is put back by its identifier")
    func absentMemberRestored() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)

        world.run([gamma])
        world.folder(id, false)
        #expect(world.section(alpha) == .visible)
        #expect(world.section(gamma) == .hidden)
    }

    @Test("A member that wasn't running at Folder on but is at Folder off goes back to its section from before")
    func absentAtFolderOn() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), mike = World.item("Mike", "M")
        world.run([alpha])
        world.place(.visible, alpha, mike)
        let id = try world.group([alpha, mike])
        world.folder(id, true)
        #expect(world.notes(id)?[mike.canonicalIdentifier] == Note(before: .visible, placed: .hidden))

        // Its app launched while the folder was on, and the item was placed with the folder.
        world.run([alpha, mike])
        world.place(.hidden, mike)
        world.folder(id, false)
        #expect(world.section(mike) == .visible)
        #expect(world.section(alpha) == .visible)
    }

    @Test("In a folder with notes, a member that was never noted stays where it is, Always Hidden included")
    func unnotedMemberStays() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C"), november = World.item("November", "N")
        world.run([alpha, gamma, november])
        world.place(.visible, alpha, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)

        world.place(.alwaysHidden, november)
        world.groups.add(november, to: id)
        try #require(world.notes(id)?[november.canonicalIdentifier] == nil)
        world.folder(id, false)
        #expect(world.section(november) == .alwaysHidden)
        #expect(world.section(alpha) == .visible)
    }

    @Test("A folder made before notes were kept sends only its running members in Hidden to Visible")
    func legacyFolder() throws {
        let world = try World()
        let hidden = World.item("Lima", "L1"), absent = World.item("Lima2", "L2"), alwaysHidden = World.item("Lima3", "L3")
        world.run([hidden, alwaysHidden])
        world.place(.hidden, hidden, absent)
        world.place(.alwaysHidden, alwaysHidden)
        let id = try world.group([hidden, absent, alwaysHidden])
        Defaults.store.set([id.uuidString], forKey: "MenuBarItemGroupManager.folderGroups")
        let legacy = GroupFolders()
        world.setUp(legacy)
        try #require(legacy.isFolder(.user(id)))
        try #require(legacy.priorSectionsEntry(for: id) == nil)

        world.folder(id, false, folders: legacy)
        #expect(!legacy.isFolder(.user(id)))
        #expect(world.section(hidden) == .visible)
        #expect(world.section(absent) == .hidden)
        #expect(world.section(alwaysHidden) == .alwaysHidden)
    }

    @Test("A member taken out of the group isn't put back, and its note goes")
    func removedMember() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), bravo = World.item("Bravo", "B"), gamma = World.item("Gamma", "C")
        world.run([alpha, bravo, gamma])
        world.place(.visible, alpha, bravo, gamma)
        let id = try world.group([alpha, bravo, gamma])
        world.folder(id, true)

        world.groups.removeMember(bravo)
        world.folder(id, false)
        #expect(world.section(alpha) == .visible)
        #expect(world.section(gamma) == .visible)
        #expect(world.section(bravo) == .hidden)
        #expect(world.notes(id) == nil)
    }

    @Test("With Always Hidden switched off, a member from Always Hidden goes back to Always Hidden")
    func alwaysHiddenOff() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.alwaysHidden, alpha)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)

        world.appState.settings.layout.enableAlwaysHiddenSection = false
        world.folder(id, false)
        #expect(world.section(alpha) == .alwaysHidden)
    }

    @Test("Undo of Folder on puts the members back, redo hides them again, and undo again puts back one that quit")
    func undoAndRedo() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), bravo = World.item("Bravo", "B")
        world.run([alpha, bravo])
        world.place(.visible, alpha)
        world.place(.alwaysHidden, bravo)
        let id = try world.group([alpha, bravo])
        let undo = world.undoManager

        undo.beginUndoGrouping()
        LayoutEditUndo.setFolder(true, for: .user(id), members: [alpha, bravo], name: "Duo", manager: world.groups, folders: world.folders, undoManager: undo)
        undo.endUndoGrouping()
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(bravo) == .hidden)

        undo.undo()
        #expect(!world.isFolder(id))
        #expect(world.section(alpha) == .visible)
        #expect(world.section(bravo) == .alwaysHidden)

        undo.redo()
        #expect(world.isFolder(id))
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(bravo) == .hidden)

        world.run([alpha])
        undo.undo()
        #expect(!world.isFolder(id))
        #expect(world.section(alpha) == .visible)
        #expect(world.section(bravo) == .alwaysHidden)
    }

    @Test("The notes are saved with fixed names and read back by a new instance")
    func notesRoundTrip() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha)
        world.place(.alwaysHidden, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)

        let stored = try #require(Defaults.store.dictionary(forKey: FolderPriorSections.defaultsKey) as? [String: [String: [String: String]]])
        #expect(stored[id.uuidString] == [
            alpha.canonicalIdentifier: ["before": "visible", "placed": "hidden"],
            gamma.canonicalIdentifier: ["before": "alwaysHidden", "placed": "hidden"],
        ])
        #expect(GroupFolders().priorSectionsEntry(for: id) == world.notes(id))
    }

    @Test("A direct manager call that would drop a folder's group is refused by the backstop: the folder and its notes stay (#300)")
    func directUngroupRefused() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)
        let notes = try #require(world.notes(id))
        let groups = world.groups.snapshot()

        world.groups.ungroup(.user(id))
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(id))
        #expect(world.notes(id) == notes)
        #expect(world.section(alpha) == .hidden)
    }

    @Test("A folder's notes go with its group, once Ungroup has put its members back")
    func prunedWithTheGroup() async throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)
        try #require(world.notes(id) != nil)

        UngroupUndo.ungroup(.user(id), name: "Duo", manager: world.groups, undoManager: nil)
        await world.waitForFolder(id, false)
        #expect(world.notes(id) == nil)
        let stored = Defaults.store.dictionary(forKey: FolderPriorSections.defaultsKey) as? [String: [String: [String: String]]]
        #expect(stored?[id.uuidString] == nil)
    }

    @Test("Ungroup, then undo, then Folder off puts the members back")
    func ungroupUndoKeepsNotes() async throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)
        let notes = try #require(world.notes(id))

        world.undoManager.beginUndoGrouping()
        UngroupUndo.ungroup(.user(id), name: "Duo", manager: world.groups, undoManager: world.undoManager)
        world.undoManager.endUndoGrouping()
        await world.waitForFolder(id, false)
        try #require(world.notes(id) == nil)

        world.undoManager.undo()
        #expect(world.isFolder(id))
        #expect(world.notes(id) == notes)
        world.folder(id, false)
        #expect(world.section(alpha) == .visible)
        #expect(world.section(gamma) == .hidden)
    }
}
