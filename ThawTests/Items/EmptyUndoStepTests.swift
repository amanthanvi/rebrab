//
//  EmptyUndoStepTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// An undo group opened for an edit that registers nothing is still a step: Undo enables and does nothing (#346). Each
/// site that opens one through LayoutEditUndo.grouped leaves none when it registers nothing, under both settings of
/// groupsByEvent (the app's history groups by event), and a site that registers still gets its one step.
@MainActor
@Suite("No-op layout edits leave no undo step", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct EmptyUndoStepTests {
    private let suites = ScratchSuites(prefix: "EmptyUndoStepTests")

    @Test("The registered inverse stays runnable and releases its history when the owner goes away")
    func deferredInverseLifetime() {
        weak var history: UndoManager?
        var ran = false
        autoreleasepool {
            let undoManager = UndoManager()
            history = undoManager
            undoManager.groupsByEvent = false
            undoManager.beginUndoGrouping()
            DeferredInverse(undoManager, actionName: "Run").fill { ran = true }
            undoManager.endUndoGrouping()
            undoManager.undo()
            undoManager.beginUndoGrouping()
            _ = DeferredInverse(undoManager, actionName: "Awaiting completion")
            undoManager.endUndoGrouping()
            #expect(undoManager.canUndo)
        }
        #expect(ran)
        #expect(history == nil)
    }

    /// A deferred registration whose helper registers nothing, and why.
    enum NoOp: CaseIterable, CustomTestStringConvertible {
        case sectionMoveToItsSection, groupMoveToItsSection, groupMoveOfNoMembers
        case movesNothing, movesAlreadyThere, batchMoveWithNothingToRestore
        case reorderWithoutAnOrder, groupReorderOfNothing, groupReorderWithoutADragStart

        var testDescription: String {
            "\(self)"
        }
    }

    private func perform(_ noOp: NoOp, appState: AppState) {
        let item = LayoutEditorWorld.item("A"), tag = item.tag
        switch noOp {
        case .sectionMoveToItsSection:
            LayoutDeferredUndo.sectionMove(of: item, from: .hidden, to: .hidden, appState: appState)
        case .groupMoveToItsSection:
            LayoutDeferredUndo.groupMove(of: [item], from: .hidden, to: .hidden, appState: appState)
        case .groupMoveOfNoMembers:
            LayoutDeferredUndo.groupMove(of: [], from: .visible, to: .hidden, appState: appState)
        case .movesNothing:
            LayoutDeferredUndo.moves(back: [:], forward: [:], appState: appState)
        case .movesAlreadyThere:
            LayoutDeferredUndo.moves(back: [.hidden: [tag]], forward: [.hidden: [tag]], appState: appState)
        case .batchMoveWithNothingToRestore:
            LayoutDeferredUndo.batchMove(forward: LayoutBatchMove(itemIDs: ["a"], section: .hidden, placement: .end), restoring: [], appState: appState)
        case .reorderWithoutAnOrder:
            LayoutDeferredUndo.reorder(nil, previous: [item], of: item, section: .visible, appState: appState)
        case .groupReorderOfNothing:
            LayoutDeferredUndo.groupReorder([], dragStart: [item], members: nil, section: .visible, appState: appState)
        case .groupReorderWithoutADragStart:
            LayoutDeferredUndo.groupReorder([item], dragStart: nil, members: nil, section: .visible, appState: appState)
        }
    }

    @Test("A deferred site that registers nothing opens no group, so Undo stays off", arguments: NoOp.allCases, [false, true])
    func deferredSites(_ noOp: NoOp, groupsByEvent: Bool) {
        let world = LayoutEditorWorld()
        let undoManager = world.appState.layoutUndo
        undoManager.groupsByEvent = groupsByEvent

        perform(noOp, appState: world.appState)

        #expect(!undoManager.canUndo, "nothing was registered, so there is no step")
        #expect(undoManager.groupingLevel == 0, "and no group was opened, not even the event's")
    }

    @Test("A group edit that changes nothing leaves no step; one that changes something is still one step", arguments: [false, true])
    func editGroupsNoOp(groupsByEvent: Bool) throws {
        let world = try FolderRestoreWorld()
        let alpha = FolderRestoreWorld.item("Alpha", "A"), gamma = FolderRestoreWorld.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha, gamma)
        let id = try world.group([alpha, gamma])
        let undoManager = world.undoManager
        undoManager.groupsByEvent = groupsByEvent
        undoManager.removeAllActions()

        LayoutEditUndo.editGroups("Nothing", manager: world.groups, undoManager: undoManager) { _ in /* Changes nothing. */ }
        #expect(!undoManager.canUndo)
        #expect(undoManager.groupingLevel == 0)

        LayoutEditUndo.editGroups("Rename", manager: world.groups, undoManager: undoManager) { $0.rename(.user(id), to: "Duo", members: []) }
        #expect(undoManager.undoActionName == "Rename")
        undoManager.undo()
        #expect(world.groups.groupSet.group(id: id)?.name == nil)
        if !groupsByEvent {
            #expect(!undoManager.canUndo, "one step")
        }
    }

    @Test("A group edit that changes nothing, with a completion that registers, still opens the group the completion needs")
    func editGroupsNoOpWithACompletion() throws {
        // Strict history: a registration outside a group raises, so this ends the test run if the group isn't opened.
        let world = try FolderRestoreWorld()
        let undoManager = world.undoManager
        #expect(!undoManager.groupsByEvent)

        LayoutEditUndo.editGroups("Nothing", manager: world.groups, undoManager: undoManager, edit: { _ in /* Changes nothing. */ }, completion: { [groups = world.groups] landed in
            guard landed else { return }
            undoManager.registerUndo(withTarget: groups) { _ in }
            undoManager.setActionName("Registered By The Completion")
        })

        #expect(undoManager.undoActionName == "Registered By The Completion")
        undoManager.undo()
        #expect(!undoManager.canUndo, "one step")
    }

    @Test("Forget Missing Items with nothing to forget leaves no step", arguments: [false, true])
    func forgetNothing(groupsByEvent: Bool) async throws {
        let saved = ["visible": [DriftWorld.key("Item-0")], "hidden": [DriftWorld.key("Item-1"), DriftWorld.key("Item-2")]]
        let fixture = try UntitledDriftFixture(suites, saved: saved)
        // No pass has run, so the controller holds no app drifted.
        let undoManager = UndoManager()
        undoManager.groupsByEvent = groupsByEvent

        LayoutEditUndo.forgetMissingUntitledItems(of: DriftWorld.bundle, controller: fixture.controller, undoManager: undoManager)

        #expect(!undoManager.canUndo)
        #expect(undoManager.groupingLevel == 0)
    }

    @Test("Make Folder on a group that already shows as a folder leaves no step and no name", arguments: [false, true])
    func makeFolderOfAFolder(groupsByEvent: Bool) throws {
        let world = try FolderRestoreWorld()
        let alpha = FolderRestoreWorld.item("Alpha", "A"), gamma = FolderRestoreWorld.item("Gamma", "C")
        world.run([alpha, gamma])
        world.place(.visible, alpha, gamma)
        let id = try world.group([alpha, gamma])
        world.folder(id, true)
        try #require(world.isFolder(id))
        let undoManager = world.undoManager
        undoManager.groupsByEvent = groupsByEvent
        undoManager.removeAllActions()
        let grouping = LayoutSelectionGrouping(items: [alpha, gamma], sectionItems: [alpha, gamma], manager: world.groups, undoManager: undoManager, isOneSection: true, screen: .open)
        try #require(grouping.selectedGroup != nil)

        grouping.makeFolder(folders: world.folders)

        #expect(!undoManager.canUndo)
        #expect(undoManager.groupingLevel == 0)
    }
}
