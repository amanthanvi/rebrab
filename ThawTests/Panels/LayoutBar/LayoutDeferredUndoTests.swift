//
//  LayoutDeferredUndoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// Layout's undo registrations that land after an await or a grant (#320): none may need an event's group to be open,
/// and in the app, whose history groups by event, each leaves the same step the raw registration left.
@MainActor
@Suite("Deferred layout undo", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct LayoutDeferredUndoTests {
    private typealias World = LayoutEditorWorld

    private static let earlierEdit = "Earlier Edit"

    /// A registration site: its name for the step, what the site registers, and what its raw helper registers.
    enum Site: CaseIterable, CustomTestStringConvertible {
        case menuMove, menuGroupMove, moveAll, selectionMove, reorder, groupReorder, groupMove

        var testDescription: String {
            "\(self)"
        }

        /// What the step is named: the item's, the group's, or the batch's.
        func stepName(of item: MenuBarItem) -> String {
            switch self {
            case .menuMove, .reorder: String(localized: "Move \(item.displayName)")
            case .menuGroupMove, .groupReorder, .groupMove: String(localized: "Move Group")
            case .moveAll, .selectionMove: LayoutBatchMoveUndo.actionName(count: 1)
            }
        }
    }

    /// The items a site works on: the control item, which Hidden and Always Hidden refuse, so an undo stops at the gate
    /// instead of reaching the menu bar, and three more to reorder.
    @MainActor
    private struct Fixture {
        let world = World()
        let control = World.item(.visibleControlItem)
        let items = ["A", "B", "C"].map { World.item($0) }
        let controller = RecordingSectionController()
        var appState: AppState {
            world.appState
        }

        init() {
            world.seat([control] + items)
            world.appState.menuBarManager.sectionController = controller
        }
    }

    /// The history with an earlier edit at the bottom, so a test sees exactly what sits on top of it.
    private func history(_ fixture: Fixture, groupsByEvent: Bool) -> UndoManager {
        let undoManager = fixture.appState.layoutUndo
        undoManager.groupsByEvent = groupsByEvent
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: fixture.appState) { _ in }
        undoManager.setActionName(Self.earlierEdit)
        undoManager.endUndoGrouping()
        return undoManager
    }

    /// Registers what the site registers after its awaits, through the code under test.
    private func deferred(_ site: Site, _ f: Fixture) {
        let state = f.appState, control = f.control, tag = f.control.tag
        switch site {
        case .menuMove:
            MenuBarSearchItemActions.recordMoveUndo(
                of: control, groupMembers: nil, from: .alwaysHidden, to: .hidden, committed: true, recordsUndo: true, appState: state
            )
        case .menuGroupMove:
            MenuBarSearchItemActions.recordMoveUndo(
                of: control, groupMembers: [control], from: .alwaysHidden, to: .hidden, committed: true, recordsUndo: true, appState: state
            )
        case .moveAll:
            LayoutDeferredUndo.moves(back: [.alwaysHidden: [tag]], forward: [.hidden: [tag]], appState: state)
        case .selectionMove:
            let plan = LayoutBatchMovePlan(itemIDs: ["a"], source: .visible, target: .hidden, previousTargetOrder: [], targetOrder: ["a"])
            LayoutSelectionActions.recordMoveUndo(
                outcome: .moved(plan),
                forward: LayoutBatchMove(itemIDs: ["a"], section: .hidden, placement: .end),
                restoring: [LayoutBatchMove(itemIDs: ["a"], section: .visible, placement: .start)],
                appState: state
            )
        case .reorder:
            LayoutDeferredUndo.reorder([f.items[2], f.items[0], f.items[1]], previous: f.items, of: control, section: .visible, appState: state)
        case .groupReorder:
            LayoutDeferredUndo.groupReorder(
                [f.items[2], f.items[0], f.items[1]], dragStart: f.items, members: [f.items[2]], section: .visible, appState: state
            )
        case .groupMove:
            LayoutDeferredUndo.groupMove(of: [control], from: .alwaysHidden, to: .hidden, appState: state)
        }
    }

    /// What the app registered before #320: the raw helper, outside any group of its own.
    private func raw(_ site: Site, _ f: Fixture) {
        let state = f.appState, control = f.control, tag = f.control.tag
        switch site {
        case .menuMove:
            LayoutSectionMoveUndo.registerUndo(of: control, from: .alwaysHidden, to: .hidden, appState: state, undoManager: state.layoutUndo)
        case .menuGroupMove, .groupMove:
            LayoutSectionMoveUndo.registerGroupUndo(of: [control], from: .alwaysHidden, to: .hidden, appState: state)
        case .moveAll:
            LayoutSectionMoveUndo.registerMoves(back: [.alwaysHidden: [tag]], forward: [.hidden: [tag]], appState: state)
        case .selectionMove:
            LayoutBatchMoveUndo.register(
                forward: LayoutBatchMove(itemIDs: ["a"], section: .hidden, placement: .end),
                restoring: [LayoutBatchMove(itemIDs: ["a"], section: .visible, placement: .start)],
                appState: state
            )
        case .reorder:
            LayoutReorderUndo.register([f.items[2], f.items[0], f.items[1]], previous: f.items, of: control, section: .visible, appState: state)
        case .groupReorder:
            LayoutReorderUndo.registerGroupReorder(
                [f.items[2], f.items[0], f.items[1]], dragStart: f.items, members: [f.items[2]], section: .visible, appState: state
            )
        }
    }

    /// What the history holds on top of the earlier edit: the step's name, and whether undoing it leaves exactly that edit
    /// (a group move whose members are gone registers no redo, so none is required).
    private func topStep(of undoManager: UndoManager) -> (name: String, leavesEarlierEdit: Bool, groupsOpen: Int) {
        let open = undoManager.groupingLevel
        let name = undoManager.undoActionName
        undoManager.undo()
        return (name, undoManager.undoActionName == Self.earlierEdit, open)
    }

    @Test("With a history that refuses a registration outside a group, the site registers one step, in a group of its own", arguments: Site.allCases)
    func registersWithoutAnOpenGroup(_ site: Site) {
        let fixture = Fixture()
        let undoManager = history(fixture, groupsByEvent: false)
        #expect(undoManager.groupingLevel == 0, "no event's group is open, as after an await")

        deferred(site, fixture)

        let step = topStep(of: undoManager)
        #expect(step.groupsOpen == 0, "the group it opened is closed")
        #expect(step.name == site.stepName(of: fixture.control))
        #expect(step.leavesEarlierEdit, "exactly one step was added")
    }

    /// What a history holds: the group level, the top step's name, and how many steps undoing takes to empty it.
    private func shape(of undoManager: UndoManager) -> (level: Int, name: String, steps: Int) {
        let level = undoManager.groupingLevel, name = undoManager.undoActionName
        var steps = 0
        for _ in 0 ..< 5 where undoManager.canUndo {
            undoManager.undo()
            steps += 1
        }
        return (level, name, steps)
    }

    @Test("With the app's history, which groups by event, the site leaves the step the raw registration left", arguments: Site.allCases)
    func leavesTheSameStepInTheApp(_ site: Site) {
        let wrapped = Fixture(), unwrapped = Fixture()
        let withWrap = wrapped.appState.layoutUndo, without = unwrapped.appState.layoutUndo
        #expect(withWrap.groupsByEvent && without.groupsByEvent, "the app's history groups by event")

        // The registration is the first of its turn. A group begun outside one opens the event's group first, so the
        // wrap's group nests in the very group the raw registration opens, and a second registration in the same turn
        // joins the same step in both, as it did before. (A hosted test never ends the turn, so the step is read
        // while the event's group is open.)
        deferred(site, wrapped)
        raw(site, unwrapped)
        for undoManager in [withWrap, without] {
            undoManager.registerUndo(withTarget: wrapped.appState) { _ in }
        }

        let after = shape(of: withWrap), before = shape(of: without)
        #expect(after.name == site.stepName(of: wrapped.control))
        #expect(after == before, "the same group level, action name and number of steps")
        #expect(after.steps == 1, "one step, the second registration in its turn included")
    }

    @Test("A registration made while a group is open joins that group, and a nested step is not made")
    func joinsAnOpenGroup() {
        let fixture = Fixture()
        let undoManager = history(fixture, groupsByEvent: false)
        undoManager.beginUndoGrouping()
        deferred(.menuMove, fixture)
        undoManager.registerUndo(withTarget: fixture.appState) { _ in }
        undoManager.endUndoGrouping()

        let step = topStep(of: undoManager)
        #expect(step.leavesEarlierEdit, "both registrations are one step: the open group was used, not a new one")
    }
}
