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

    @Test("The same item-menu command moves spacers and regular items")
    func mixedMoves() async throws {
        let world = World()
        let controller = controller(in: world)
        let spacer = try World.spacer(), app = World.item("Alpha")
        world.seat([spacer, app])
        let landed = await MenuBarSearchItemActions.$cacheRefreshOverride.withValue({}) {
            await MenuBarSearchItemActions.performMove([spacer, app], to: .hidden, appState: world.appState)
        }
        #expect(Set(landed) == [spacer.tag, app.tag])
        #expect(controller.section(for: spacer) == .hidden)
        #expect(controller.section(for: app) == .hidden)
        #expect(world.appState.layoutFeedback.refusal == nil)
    }

    @Test("The notch suggestion leaves out a spacer and keeps the app it can move")
    func notchSuggestionOmitsSpacers() throws {
        let spacer = try World.spacer(), app = World.item("Alpha")
        let notch = spacer.bounds.union(app.bounds)
        let suggested = LayoutSuggestions.itemsBehindNotch([spacer, app], notchRects: [notch])
        #expect(suggested.map(\.tag) == [app.tag])
    }

    @Test("The out-of-room action can move a spacer without hiding its owner")
    func makeRoomMovesASpacerIndependently() throws {
        let spacer = try World.spacer(), app = World.item("Alpha")
        let result = OutOfRoomWarning.movableToHidden([spacer, app], record: [:], live: [spacer, app])
        #expect(result.movable.map(\.tag) == [spacer.tag, app.tag])
        #expect(result.refusals.isEmpty)
    }

    @Test("Native Command-drag adoption records both spacer and app assignments")
    func nativeDragAdoptsTheSpacer() throws {
        let world = World()
        let controller = controller(in: world)
        let spacer = try World.spacer(), app = World.item("Alpha")
        world.seat([spacer, app])
        var notices: [String] = []
        ObservedMembershipAdoption.commit([(.hidden, [app, spacer])], reason: "test drag", afterUserDrag: true, appState: world.appState) {
            notices.append($0.message)
        }
        #expect(notices.isEmpty)
        #expect(controller.section(for: spacer) == .hidden)
        #expect(controller.section(for: app) == .hidden)
        notices.removeAll()
        ObservedMembershipAdoption.commit([(.hidden, [spacer])], reason: "observed", afterUserDrag: false, appState: world.appState) {
            notices.append($0.message)
        }
        #expect(notices.isEmpty)
    }

    @Test("A hidden spacer with no cached window can be moved back by Undo")
    func hiddenSpacerUndo() async throws {
        let world = World()
        let controller = controller(in: world)
        let app = world.appState
        let manager = app.spacerManager
        manager.performSetup(controller: controller)
        defer { manager.replaceSpacers([]) }
        let added = try #require(manager.addSpacer(in: .hidden, at: 0, order: [], undoManager: nil))
        let undo = app.layoutUndo
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        LayoutSectionMoveUndo.registerUndo(of: added.layoutItem, from: .visible, to: .hidden, appState: app, undoManager: undo)
        undo.endUndoGrouping()
        #if DEBUG
            let record = LayoutSectionMoveUndo.TaskRecord()
            MenuBarSearchItemActions.$resultsForTesting.withValue(.init()) {
                MenuBarSearchItemActions.$cacheRefreshOverride.withValue({}) {
                    LayoutSectionMoveUndo.$tasksForTesting.withValue(record) { undo.undo() }
                }
            }
            for task in record.tasks { await task.value }
            #expect(controller.section(for: added.identifier) == .visible)
            #expect(undo.canRedo)
            #expect(manager.displayedIDs == [added.id])
        #endif
    }

    @Test("The live batch inventory admits a spacer in every enabled section")
    func executorAcceptsARealSpacer() async throws {
        let world = World()
        _ = controller(in: world)
        let spacer = try World.spacer(), app = World.item("Alpha")
        world.seat([spacer, app])
        let snapshot = LayoutBatchMoveExecutor.snapshot(appState: world.appState)
        #expect(snapshot.entry(spacer.uniqueIdentifier)?.assignableSections.contains(.hidden) == true)
        var committed: LayoutBatchMovePlan?
        let executor = LayoutBatchMoveExecutor(snapshot: { snapshot }, noteUserInput: { _ in }, commit: { committed = $0; return true }, barFollows: nil)
        let move = LayoutBatchMove(itemIDs: [app.uniqueIdentifier, spacer.uniqueIdentifier], section: .hidden, placement: .end)
        let plan = try move.plan(in: snapshot).get()
        #expect(await executor.run(move) == .moved(plan))
        #expect(committed == plan)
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
