//
//  LayoutUndoLandingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056 with #353: Layout undo steps that land. A single item's undo or redo and a keyboard move go through Search's
/// move, whose result message these tests take (`MenuBarSearchItemActions.resultsForTesting`) instead of showing it, so
/// nothing here puts a window on screen. An undo that waits on no answer registers its whole redo at once, so an early
/// Redo still runs; one that asks fills it with what landed. Each step's name is read as it's registered.
@MainActor
@Suite("Layout undo steps that land", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct LayoutUndoLandingTests {
    private typealias World = FolderRestoreWorld

    private static let earlierEdit = "Earlier Edit"

    init() {
        // A swap left by another suite would refuse the group edits here.
        SwapMemory.clear()
    }

    /// Runs body with Search's result messages taken, not shown, its cache refresh stubbed (no inventory read), and waits for the Layout tasks it started.
    private func run(_ world: World, _ results: MenuBarSearchItemActions.MoveResultRecord, _ body: () -> Void) async {
        await MenuBarSearchItemActions.$cacheRefreshOverride.withValue({}) {
            await MenuBarSearchItemActions.$resultsForTesting.withValue(results) {
                await world.awaitingLayoutTasks(body)
            }
        }
    }

    /// item, moved from Visible into Hidden as the layout bar's drop records it, in a step of its own.
    private func movedIntoHidden(_ world: World, _ item: MenuBarItem) throws {
        world.run([item])
        world.place(.visible, item)
        world.undoManager.beginUndoGrouping()
        let landed = LayoutSectionMoveUndo.setSection(
            .hidden, of: item, from: .visible, controller: world.controller, appState: world.appState, undoManager: world.undoManager
        )
        world.undoManager.endUndoGrouping()
        try #require(landed)
    }

    @Test("A single item's Undo out of a locked section lands after its answer and fills its Redo, which lands too")
    func landedSingleItemUndoFillsItsRedo() async throws {
        let world = try World()
        let item = World.item("Kilo", "K")
        try movedIntoHidden(world, item)
        try world.lock([.hidden], answering: [.granted])
        let results = MenuBarSearchItemActions.MoveResultRecord()

        await run(world, results) { world.undoManager.undo() }
        #expect(world.script.asked == 1)
        #expect(world.section(item) == .visible)
        #expect(world.undoManager.canRedo)
        #expect(!world.undoManager.canUndo, "landing added no step")

        await run(world, results) { world.undoManager.redo() }
        #expect(world.section(item) == .hidden, "the Redo was filled, and ran")
        #expect(world.script.asked == 1, "into a locked section, it asks nothing")
        #expect(world.undoManager.canUndo)
        // The report follows the apply, in a task of its own: the move itself completed on its commit.
        await RevealLockFixture.yield { results.shown.count == 2 }
        #expect(results.shown.count == 2, "each landing said so, without a window")
    }

    @Test("A keyboard move that lands is one step after the earlier edit, named for its item, and announced once")
    func landedKeyboardMoveIsOneStep() async throws {
        let world = try World()
        let item = World.item("Lima", "L")
        world.run([item])
        world.place(.visible, item)
        world.undoManager.beginUndoGrouping()
        world.undoManager.registerUndo(withTarget: world.appState) { _ in /* The earlier edit. */ }
        world.undoManager.setActionName(Self.earlierEdit)
        world.undoManager.endUndoGrouping()
        let results = MenuBarSearchItemActions.MoveResultRecord()
        var announced = 0

        await run(world, results) {
            LayoutBarKeyboard.performSectionMove(
                tag: item.tag, from: .visible, to: .hidden, appState: world.appState, undoManager: world.undoManager,
                landed: { announced += 1 }
            )
        }
        let name = String(localized: "Move \(item.displayName)")
        #expect(world.section(item) == .hidden)
        #expect(announced == 1)
        #expect(world.undoManager.undoActionName == name)

        await run(world, results) { world.undoManager.undo() }
        #expect(world.section(item) == .visible)
        #expect(world.undoManager.undoActionName == Self.earlierEdit, "one undo reaches the earlier edit")
        #expect(world.undoManager.redoActionName == name)
        #expect(announced == 1, "the undo isn't announced as a keyboard move")
    }

    @Test("With no lock, an Undo then an immediate Redo, before the Undo has landed, redoes")
    func earlyRedoWithoutALockRedoes() async throws {
        let world = try World()
        let item = World.item("Mike", "M")
        try movedIntoHidden(world, item)
        let results = MenuBarSearchItemActions.MoveResultRecord()
        let record = LayoutSectionMoveUndo.TaskRecord()
        await MenuBarSearchItemActions.$resultsForTesting.withValue(results) {
            LayoutSectionMoveUndo.$tasksForTesting.withValue(record) {
                world.undoManager.undo()
                world.undoManager.redo()
            }
            for task in record.tasks {
                await task.value
            }
        }
        #expect(record.tasks.count == 2, "the Redo ran its move at once, as the Undo had registered it whole")
        #expect(world.undoManager.canUndo)
        #expect(world.undoManager.undoActionName == String(localized: "Move \(item.displayName)"))
    }

    @Test("A step named before a lock is turned on names no item or group once it's undone under the lock")
    func stepNamesAreReadAtEachRegistration() async throws {
        let world = try World()
        let item = World.item("November", "N"), one = World.item("Oscar", "O"), two = World.item("Papa", "P")
        world.run([item, one, two])
        world.place(.visible, one, two)
        let pair = try world.group([one, two])
        UngroupUndo.ungroup(.user(pair), name: "Secret Pair", manager: world.groups, undoManager: world.undoManager)
        #expect(world.undoManager.undoActionName == UngroupUndo.actionName("Secret Pair"))
        try movedIntoHidden(world, item)
        #expect(world.undoManager.undoActionName == String(localized: "Move \(item.displayName)"))

        // A lock on another section: nothing here asks, but nothing is named now.
        try world.lock([.alwaysHidden], answering: [])
        let results = MenuBarSearchItemActions.MoveResultRecord()
        await run(world, results) { world.undoManager.undo() }
        #expect(world.section(item) == .visible)
        #expect(world.undoManager.redoActionName == String(localized: "Move Item"))
        world.undoManager.undo()
        await world.settle { world.groups.groupSet.group(id: pair) != nil }
        #expect(world.groups.groupSet.group(id: pair) != nil)
        #expect(world.undoManager.redoActionName == UngroupUndo.actionName(nil))
        #expect(world.script.asked == 0)
    }

    @Test("A reorder named before a lock is turned on registers its redo, under the lock, naming no item")
    func reorderRedoNamedAtRegistration() throws {
        let world = try World()
        let safari = World.item("Safari", "S"), tango = World.item("Tango", "T")
        world.run([safari, tango])
        world.place(.hidden, safari, tango)
        world.undoManager.beginUndoGrouping()
        LayoutReorderUndo.register([tango, safari], previous: [safari, tango], of: safari, section: .hidden, appState: world.appState)
        world.undoManager.endUndoGrouping()
        #expect(world.undoManager.undoActionName == String(localized: "Move \(safari.displayName)"))

        try world.lock([.hidden], answering: [])
        world.undoManager.undo()
        #expect(world.undoManager.redoActionName == String(localized: "Move Item"))
        #expect(world.script.asked == 0, "an order write asks nothing (RC5)")
    }

    @Test("A multi-selection Undo out of a locked section that partly lands is redone, and undone again, for what landed")
    func partlyLandedMultiSelectionUndoKeepsOnlyWhatLanded() async throws {
        let world = try World()
        let one = World.item("Quebec", "Q"), two = World.item("Romeo", "R")
        // In Hidden's list too, so each step's plan is a move between sections, not a reorder.
        world.world.seat([one, two], in: .hidden)
        world.place(.hidden, one, two)
        try world.lock([.hidden], answering: [.granted, .granted])
        let forward = LayoutBatchMove(itemIDs: [one, two].map(\.uniqueIdentifier), section: .hidden, placement: .end)
        // Two steps back to Visible: one's, then two's.
        let restoring = [
            LayoutBatchMove(itemIDs: [one.uniqueIdentifier], section: .visible, placement: .start),
            LayoutBatchMove(itemIDs: [two.uniqueIdentifier], section: .visible, placement: .end),
        ]
        world.undoManager.beginUndoGrouping()
        LayoutBatchMoveUndo.register(forward: forward, restoring: restoring, appState: world.appState)
        world.undoManager.endUndoGrouping()

        // Two's way back is refused at the commit, one's isn't.
        world.context.refusesKeys = [two.canonicalIdentifier]
        await world.awaitingLayoutTasks { world.undoManager.undo() }
        #expect(world.script.asked == 1)
        #expect(world.section(one) == .visible && world.section(two) == .hidden)

        world.context.refusesKeys = []
        world.world.seat([one], in: .visible)
        world.world.seat([two], in: .hidden)
        await world.awaitingLayoutTasks { world.undoManager.redo() }
        #expect(world.section(one) == .hidden)
        #expect(world.undoManager.undoActionName == LayoutBatchMoveUndo.actionName(count: 1), "the redo moved what the undo did")

        world.world.seat([], in: .visible)
        world.world.seat([two, one], in: .hidden)
        await world.awaitingLayoutTasks { world.undoManager.undo() }
        #expect(world.script.asked == 2)
        #expect(world.section(one) == .visible)
        #expect(world.section(two) == .hidden, "it never moved, so it isn't moved back: a whole inverse would take it to Visible")
    }
}
