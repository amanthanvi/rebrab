//
//  FolderRestoreEdgeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #291 at its edges: the reveal lock, hiding being unavailable, a swap, a layout replaced whole, an app's item that
/// arrived during the folder, an item whose title changes, a folder the user moved to Visible, and Per-app hiding.
@MainActor
@Suite("Folder restore edges", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct FolderRestoreEdgeTests {
    private typealias World = FolderRestoreWorld
    private typealias Note = FolderPriorSections.Note

    /// Alpha from Visible and Gamma from Hidden, in a folder.
    private func folderOfTwo(_ world: World) throws -> (UUID, MenuBarItem, MenuBarItem) {
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)
        try #require(world.section(alpha) == .hidden)
        return (id, alpha, gamma)
    }

    // MARK: The reveal lock

    @Test("With Hidden locked, a dismissed Touch ID leaves the folder on, its members where they are and its notes kept")
    func lockCancelKeepsEverything() async throws {
        let world = try World()
        let (id, alpha, gamma) = try folderOfTwo(world)
        let notes = try #require(world.notes(id))
        try world.lock(answering: [.dismissed])

        world.folder(id, false)
        await world.settle { world.script.asked == 1 }
        #expect(world.script.asked == 1)
        #expect(world.isFolder(id))
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(gamma) == .hidden)
        #expect(world.notes(id) == notes)
    }

    @Test("With Hidden locked, one Touch ID puts back running and quit members alike")
    func oneAuthorizationForAll() async throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), bravo = World.item("Bravo", "B"), gamma = World.item("Gamma", "C")
        world.run([alpha, bravo, gamma])
        world.place(.visible, alpha, bravo)
        world.place(.hidden, gamma)
        let id = try world.group([alpha, bravo, gamma])
        world.folder(id, true)
        world.run([alpha, gamma])
        try world.lock(answering: [.granted])
        let refreshesBefore = world.refreshes

        world.folder(id, false)
        await world.settle { !world.isFolder(id) }
        #expect(world.script.asked == 1)
        #expect(!world.isFolder(id))
        #expect(world.section(alpha) == .visible)
        #expect(world.section(bravo) == .visible, "not running, put back by its identifier under the same grant")
        #expect(world.section(gamma) == .hidden)
        #expect(world.refreshes == refreshesBefore + 1)
        #expect(world.notes(id) == nil)
    }

    @Test("With Hidden locked and every member already where it goes, Folder off asks nothing")
    func nothingToMoveAsksNothing() async throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), gamma = World.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.hidden, alpha, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)
        try world.lock(answering: [.dismissed])

        world.folder(id, false)
        await world.settle()
        #expect(world.script.asked == 0)
        #expect(!world.isFolder(id))
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(gamma) == .hidden)
        #expect(world.notes(id) == nil)
    }

    @Test("Hiding unavailable: a member going back to Always Hidden is refused and keeps its note; the rest go back")
    func hidingUnavailableKeepsNotes() throws {
        let world = try World()
        let alpha = World.item("Alpha", "A"), bravo = World.item("Bravo", "B")
        world.run([alpha, bravo])
        world.place(.alwaysHidden, alpha)
        world.place(.visible, bravo)
        let id = try world.group([alpha, bravo])
        world.folder(id, true)

        world.hider.unavailableReason = "No hiding in this test"
        world.folder(id, false)
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(bravo) == .visible)
        #expect(world.notes(id) == [alpha.canonicalIdentifier: Note(before: .alwaysHidden, placed: .hidden)])
        #expect(!world.isFolder(id))
    }

    // MARK: A folder the user moved to Visible

    /// The folder's group moved to Visible; Juliet joins from Visible and brings its app's item from Always Hidden,
    /// which the folder places in Visible. Delta stayed in Hidden.
    private func movedFolder(_ world: World) throws -> (id: UUID, sibling: MenuBarItem, delta: MenuBarItem) {
        let alpha = World.item("Alpha", "A"), delta = World.item("Delta", "D")
        world.run([alpha, delta])
        world.place(.visible, alpha, delta)
        let id = try world.group([alpha, delta])
        world.folder(id, true)
        world.place(.visible, alpha)

        let juliet = World.item("Juliet", "J"), sibling = World.item("Juliet", "S")
        world.run([alpha, delta, juliet, sibling])
        world.place(.visible, juliet)
        world.place(.alwaysHidden, sibling)
        world.join(juliet, to: id)
        try #require(world.section(sibling) == .visible)
        try #require(world.notes(id)?[sibling.canonicalIdentifier] == Note(before: .alwaysHidden, placed: .visible))
        return (id, sibling, delta)
    }

    @Test("An item a folder in Visible took from Always Hidden goes back to Always Hidden")
    func siblingPlacedInVisibleGoesBack() throws {
        let world = try World()
        let (id, sibling, delta) = try movedFolder(world)

        world.folder(id, false)
        #expect(world.section(sibling) == .alwaysHidden)
        #expect(world.section(delta) == .visible)
    }

    @Test("One authorization covers the whole restore: a dismissed Touch ID moves nothing, not even a move it didn't need")
    func dismissedMovesNothing() async throws {
        let world = try World()
        let (id, sibling, delta) = try movedFolder(world)
        try world.lock(answering: [.dismissed])

        world.folder(id, false)
        await world.settle { world.script.asked == 1 }
        #expect(world.script.asked == 1)
        #expect(world.section(sibling) == .visible)
        #expect(world.section(delta) == .hidden)
        #expect(world.isFolder(id))
    }

    // MARK: Swaps and whole layouts

    @Test("While items are swapped, Folder on and off are refused and say so")
    func swapRefuses() throws {
        let world = try World()
        let (id, alpha, _) = try folderOfTwo(world)
        let notes = world.notes(id)
        let bravo = World.item("Bravo", "B"), charlie = World.item("Charlie", "C2")
        world.run([alpha, bravo, charlie])
        world.place(.visible, bravo, charlie)
        let other = try world.group([bravo, charlie])
        SwapMemory(sectionsBefore: [:], sectionsSwapped: [:], orderBefore: [:]).save()

        world.folder(id, false)
        #expect(world.isFolder(id))
        #expect(world.section(alpha) == .hidden)
        #expect(world.notes(id) == notes)
        #expect(world.appState.layoutFeedback.refusal != nil)

        world.folder(other, true)
        #expect(!world.isFolder(other))
        #expect(world.section(bravo) == .visible)
        #expect(world.notes(other) == nil)
        SwapMemory.clear()
    }

    @Test("A reset while the folder is on becomes the folder's notes, so Folder off moves nothing")
    func resetResaves() throws {
        let world = try World()
        let (id, alpha, gamma) = try folderOfTwo(world)

        world.appState.itemManager.resetControllerAssignment(
            to: [alpha.canonicalIdentifier: .hidden, gamma.canonicalIdentifier: .hidden],
            controller: world.controller
        )
        #expect(world.notes(id)?[alpha.canonicalIdentifier] == Note(before: .hidden, placed: .hidden))
        world.folder(id, false)
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(gamma) == .hidden)
    }

    @Test("A profile apply while the folder is on becomes the folder's notes, so Folder off moves nothing")
    func profileApplyResaves() throws {
        let world = try World()
        let (id, alpha, gamma) = try folderOfTwo(world)

        world.appState.itemManager.commitProfileLayout(
            itemSectionMap: [alpha.canonicalIdentifier: "hidden", gamma.canonicalIdentifier: "alwaysHidden"],
            itemOrder: ["hidden": [alpha.canonicalIdentifier], "alwaysHidden": [gamma.canonicalIdentifier]],
            to: world.controller
        )
        world.folder(id, false)
        #expect(world.section(alpha) == .hidden)
        #expect(world.section(gamma) == .alwaysHidden)
    }

    @Test("A profile that corrects only a spacer leaves folder notes and order writers alone")
    func spacerCorrectionKeepsFolderNotes() async throws {
        let world = try World()
        let (id, alpha, _) = try folderOfTwo(world)
        let notes = try #require(world.notes(id))
        #expect(notes[alpha.canonicalIdentifier]?.before == .visible)
        let groups = world.groups.groupSet
        let spacer = MenuBarSpacer()
        Defaults.set(try JSONEncoder().encode([spacer]), forKey: .menuBarSpacers)
        let identifier = "com.stonerl.Thaw:\(MenuBarSpacerIdentity.legacyAutosavePrefix)\(spacer.id.uuidString)"
        world.controller.setSection(.hidden, identifier: identifier)

        let report = LayoutApplyReport()
        let appliedOrder = await LayoutApplyReport.$current.withValue(report) {
            await world.appState.itemManager.applyProfileAsUserEdit(
                itemSectionMap: world.controller.sectionAssignment.mapValues(\.rawValue),
                itemOrder: OrderRecording.savedOrder(from: world.controller.sectionItemOrder),
                controller: world.controller,
                override: nil,
                groups: .leave,
                input: .imported,
                permit: TestWritePermit.make()
            )
        }
        #expect(!appliedOrder && report.writtenKeys.isEmpty)
        #expect(report.spacersKeptVisible == [spacer.id])
        #expect(world.notes(id) == notes && world.groups.groupSet == groups)
    }

    // MARK: Apps and identities

    @Test("An app's item that arrived while the folder was on follows its app back")
    func lateAppItemFollows() throws {
        let world = try World()
        let xray = World.item("Xray", "X1"), bravo = World.item("Bravo", "B")
        world.run([xray, bravo])
        world.place(.visible, xray)
        world.place(.hidden, bravo)
        let id = try world.group([xray, bravo])
        world.folder(id, true)

        let arrived = World.item("Xray", "X2")
        world.run([xray, bravo, arrived])
        world.place(.hidden, arrived)
        world.folder(id, false)
        #expect(world.section(xray) == .visible)
        #expect(world.section(arrived) == .visible)
        #expect(world.section(bravo) == .hidden)
    }

    /// The Groups tab passes no members of its own, so setFolder finds the group's running members by their stored
    /// identifiers. A member whose title changes keeps its identifier, so it's still found after the change.
    @Test("Folder on and off find the group's running members themselves, one whose title changed included")
    func membersFoundByIdentifier() throws {
        let world = try World()
        let dato = LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("com.sindresorhus.Dato"), title: "Tue 1 Dec 10:42", instanceIndex: 0))
        let alpha = World.item("Alpha", "A")
        world.run([dato, alpha])
        world.place(.visible, dato, alpha)
        let id = try world.group([dato, alpha])

        world.folder(id, true)
        #expect(world.section(dato) == .hidden, "found running, so moved with the folder")
        #expect(world.section(alpha) == .hidden)
        world.folder(id, false)
        #expect(world.section(dato) == .visible)

        Defaults.store.set([id.uuidString], forKey: "MenuBarItemGroupManager.folderGroups")
        let legacy = GroupFolders()
        world.setUp(legacy)
        let retitled = LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("com.sindresorhus.Dato"), title: "Tue 1 Dec 10:43", instanceIndex: 0))
        try #require(retitled.canonicalIdentifier == dato.canonicalIdentifier)
        world.run([retitled, alpha])
        world.place(.hidden, dato, alpha)
        world.folder(id, false, folders: legacy)
        #expect(world.section(dato) == .visible, "a folder made before notes were kept finds it running under its new title")
    }

    /// Per-app shows an app whole while any item of it is in Visible, so the restore's carry (AbsentAppSiblings) takes
    /// the app's quit items along; under Standard each goes back to its own section.
    @Test("Under Per-app an app's quit member follows its running one; under Standard it keeps its own section", arguments: [true, false])
    func perApp(perApp: Bool) throws {
        let world = try World()
        let xray = World.item("Xray", "X1"), quit = World.item("Xray", "X3"), bravo = World.item("Bravo", "B")
        world.run([xray, quit, bravo])
        world.place(.visible, xray)
        world.place(.hidden, quit, bravo)
        let id = try world.group([xray, quit, bravo])
        world.folder(id, true)

        world.run([xray, bravo])
        GroupFolders.$perAppForTesting.withValue(perApp) {
            world.folder(id, false)
        }
        #expect(world.section(xray) == .visible)
        #expect(world.section(quit) == (perApp ? .visible : .hidden))
        #expect(world.section(bravo) == .hidden)
    }
}
