//
//  SpacerRefusalPathTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite(.scratchDefaults)
struct SpacerRefusalPathTests {
    private typealias World = LayoutEditorWorld

    private func controller(in world: World) -> RebrabSectionController {
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        world.appState.menuBarManager.sectionController = controller
        world.appState.itemManager.appState = world.appState
        return controller
    }

    @Test("Strict refusal identity leaves external activation and automatic spacer anchors as before")
    func refusalIdentityLeavesOtherPoliciesAlone() {
        let title = MenuBarSpacerManager.autosavePrefix + UUID().uuidString
        let removed = World.item(MenuBarItemTag(namespace: .thaw, title: title))
        let lookalike = World.item(MenuBarItemTag(namespace: .string("com.example.foreign"), title: title))
        #expect(!removed.isUserActionable)
        #expect(lookalike.isUserActionable)
        #expect(!MenuBarSpacerIdentity.matches(removed.tag) && !MenuBarSpacerIdentity.matches(lookalike.tag))
        #expect(MenuBarSpacerManager.isSpacerTag(lookalike.tag))
        let items = [World.item("Zulu"), lookalike, World.item("Alpha")]
        #expect(MenuBarItemAlphabeticalOrder.sorted(items, groups: [], direction: .ascending).map(\.tag) == items.map(\.tag))
    }

    @Test("Search explains single and spacer-only moves and moves eligible items in a mixed batch")
    func searchPreservesPartialBatchAndSpacerFeedback() async throws {
        let world = World()
        let controller = controller(in: world)
        let spacer = try World.spacer(), app = World.item("Alpha")
        world.seat([spacer, app])

        MenuBarSearchItemActions.move(spacer, to: .hidden, appState: world.appState)
        #expect(world.appState.layoutFeedback.refusal?.message == MenuBarSpacerIdentity.visibleOnlyReason)
        world.appState.layoutFeedback.clear()
        MenuBarSearchItemActions.move([spacer], to: .hidden, appState: world.appState)
        #expect(world.appState.layoutFeedback.refusal?.message == MenuBarSpacerIdentity.visibleOnlyReason)
        world.appState.layoutFeedback.clear()
        MenuBarSearchItemActions.move([spacer, World.item(.hiddenControlItem)], to: .hidden, appState: world.appState)
        #expect(world.appState.layoutFeedback.refusal == nil, "the request was not just for spacers")
        MenuBarSearchItemActions.move([spacer, app], to: .hidden, appState: world.appState)
        #expect(try await eventually { controller.section(for: app) == .hidden })
        #expect(controller.section(for: spacer) == .visible)
        #expect(world.appState.layoutFeedback.refusal == nil)
    }

    @Test("The notch suggestion leaves out a spacer and keeps the app it can move")
    func notchSuggestionOmitsSpacers() throws {
        let spacer = try World.spacer(), app = World.item("Alpha")
        let notch = spacer.bounds.union(app.bounds)
        let suggested = LayoutSuggestions.itemsBehindNotch([spacer, app], notchRects: [notch])
        #expect(suggested.map(\.tag) == [app.tag])
    }

    @Test("The out-of-room action gives a spacer the spacer refusal and offers the other item")
    func makeRoomExplainsTheSpacerRefusal() throws {
        let spacer = try World.spacer(), app = World.item("Alpha")
        let result = OutOfRoomWarning.movableToHidden([spacer, app], record: [:], live: [spacer, app])
        #expect(result.movable.map(\.tag) == [app.tag])
        #expect(result.refusals.map(\.message) == [MenuBarSpacerIdentity.visibleOnlyReason])
    }

    @Test("Native Command-drag adoption explains a refused spacer assignment and still adopts the app")
    func nativeDragReportsTheRefusalWithoutAdoptingTheSpacer() throws {
        let world = World()
        let controller = controller(in: world)
        let spacer = try World.spacer(), app = World.item("Alpha")
        world.seat([spacer, app])
        var notices: [String] = []
        ObservedMembershipAdoption.commit([(.hidden, [app, spacer])], reason: "test drag", afterUserDrag: true, appState: world.appState) {
            notices.append($0.message)
        }
        #expect(notices == [MenuBarSpacerIdentity.visibleOnlyReason])
        #expect(controller.section(for: spacer) == .visible)
        #expect(controller.section(for: app) == .hidden)
        notices.removeAll()
        ObservedMembershipAdoption.commit([(.hidden, [spacer])], reason: "observed", afterUserDrag: false, appState: world.appState) {
            notices.append($0.message)
        }
        #expect(notices.isEmpty)
    }

    @Test("An existing undo of a legacy spacer move refuses without registering redo")
    func refusedSingleUndoDoesNotRegisterRedo() throws {
        let world = World()
        _ = controller(in: world)
        let spacer = try World.spacer()
        world.seat([spacer])
        let undo = world.appState.layoutUndo
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: world.appState) { appState in
            LayoutBarKeyboard.performSectionMove(
                tag: spacer.tag, from: .visible, to: .hidden, appState: appState, undoManager: appState.layoutUndo
            )
        }
        undo.endUndoGrouping()
        undo.undo()
        #expect(!undo.canRedo)
        #expect(world.appState.layoutFeedback.refusal?.message == MenuBarSpacerIdentity.visibleOnlyReason)

        // An explicit empty group makes canUndo true. Let registration open an event group instead.
        let registration = UndoManager()
        LayoutSectionMoveUndo.registerUndo(of: spacer, from: .hidden, to: .visible, appState: world.appState, undoManager: registration)
        #expect(registration.groupingLevel == 0)
    }

    @Test("Batch undo checks a spacer after the first restorable item before it runs anything", arguments: [false, true])
    func refusedMixedUndoLeavesBothItemsAndNoRedo(selection: Bool) throws {
        let world = World()
        let controller = controller(in: world)
        let app = World.item("Alpha"), spacer = try World.spacer()
        world.seat([app, spacer])
        let undo = world.appState.layoutUndo
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        if selection {
            let forward = LayoutBatchMove(itemIDs: [app.uniqueIdentifier, spacer.uniqueIdentifier], section: .visible, placement: .end)
            let restoring = [app, spacer].map { LayoutBatchMove(itemIDs: [$0.uniqueIdentifier], section: .hidden, placement: .end) }
            LayoutBatchMoveUndo.register(forward: forward, restoring: restoring, appState: world.appState)
        } else {
            LayoutSectionMoveUndo.registerMoves(back: [.hidden: [app.tag, spacer.tag]], forward: [.visible: [app.tag, spacer.tag]], appState: world.appState)
        }
        undo.endUndoGrouping()
        undo.undo()
        #expect(!undo.canRedo)
        #expect(world.appState.layoutFeedback.refusal?.message == MenuBarSpacerIdentity.visibleOnlyReason)
        #expect(controller.sectionAssignment.isEmpty)
    }

    @Test("The live batch inventory classifies a spacer and the executor declines before commit")
    func executorRefusesARealSpacerBeforeCommit() async throws {
        let world = World()
        _ = controller(in: world)
        let spacer = try World.spacer(), app = World.item("Alpha")
        world.seat([spacer, app])
        let snapshot = LayoutBatchMoveExecutor.snapshot(appState: world.appState)
        #expect(snapshot.entry(spacer.uniqueIdentifier)?.isSpacer == true)
        var commits = 0
        let executor = LayoutBatchMoveExecutor(snapshot: { snapshot }, noteUserInput: { _ in }, commit: { _ in commits += 1; return true }, barFollows: nil)
        let move = LayoutBatchMove(itemIDs: [app.uniqueIdentifier, spacer.uniqueIdentifier], section: .hidden, placement: .end)
        #expect(await executor.run(move) == .refused(.spacerVisibleOnly))
        #expect(commits == 0)
    }

    private final class QuietHider: SectionHiding {
        let unavailableReason: String? = nil
        let isPerApp = false
        let perAppHidden: Set<String> = []
        let perAppUntracked: Set<String> = []
        let perAppChangedExternally: Set<String> = []

        func userWantsHidden(_: Set<String>) { /* The test's hider has no external state. */ }
        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome { .applied(plan) }
    }
}
