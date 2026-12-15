//
//  OrganizeConcurrentEditTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Organize Now and a Layout edit made while it or its undo runs (#461 B1, N1): Organize supersedes no queued write, and
/// its own write for a section that changed since drops and says so; its undo supersedes only the writes queued before it
/// was asked for. Organize runs on the app's own environment and writers (organizeEnvironment, organizeWriters), with only
/// the bar read and the store a test's.
@MainActor
@Suite("Organize and a Layout edit made while it runs (#461)", .serialized, .scratchDefaults)
struct OrganizeConcurrentEditTests {
    private typealias World = ConcealedOrderWriteWorld

    private static let open = OrganizeRun.Gates(
        underRebrab: true, canWriteTable: true, stoodDown: false, screenLocked: false, barHidden: false, roomInForce: false
    )

    /// The read the app takes, from the world's cache and table: every cached item keyed by its status key.
    private static func read(_ seams: ConcealedWriteSeams) -> OrganizeRun.Read {
        let items = seams.manager.itemCache.managedItems
        let keys = Dictionary(items.map { ($0.canonicalIdentifier, seams.key($0)) }, uniquingKeysWith: { first, _ in first })
        return OrganizeRun.Read(items: items, places: [:], keys: keys, values: seams.store.raw, displays: [])
    }

    /// The app's environment over the world: the store and the read are the test's, everything else the app's.
    private static func environment(_ seams: ConcealedWriteSeams) -> OrganizeRun.Environment {
        var environment = seams.manager.organizeEnvironment(controller: seams.controller)
        environment.store = { seams.permitted }
        environment.read = { Self.read(seams) }
        environment.callOffDrift = {}
        environment.refreshCache = {}
        return environment
    }

    private static func organize(_ seams: ConcealedWriteSeams, environment: OrganizeRun.Environment) async -> (OrganizeRun.Outcome, OrganizeNow.Written?) {
        await seams.run {
            await OrganizeRun.run(
                recorded: { seams.manager.organizeRecord(controller: seams.controller) },
                revisions: { MenuBarItemManager.organizeRevisions(controller: seams.controller) },
                revealed: { nil },
                repairs: seams.manager.repairs,
                environment: environment
            )
        }
    }

    @Test("Control: with no edit meanwhile, Organize writes Hidden's recorded order")
    func organizeWritesHiddenWithNoEdit() async {
        let a = World.item("A", pid: 601), b = World.item("B", pid: 602), c = World.item("C", pid: 603)
        // Recorded [C, B, A]; the table holds them as [A, B, C].
        let seams = ConcealedWriteSeams(hidden: [c, b, a])
        let (outcome, _) = await Self.organize(seams, environment: Self.environment(seams))
        // The fake store notes no write outcomes, so Organize can't count what moved; the write itself is what's checked.
        #expect(outcome != .sectionChanged(moved: 0))
        #expect(seams.store.recordedOrders.count == 1)
        #expect(seams.tableOrders([c, b, a]))
    }

    @Test("B1: a Hidden edit made during Organize's bar read lands; Organize's own Hidden write drops and says the section changed")
    func editDuringOrganizeReadLands() async {
        let a = World.item("A", pid: 611), b = World.item("B", pid: 612), c = World.item("C", pid: 613)
        let seams = ConcealedWriteSeams(hidden: [c, b, a])
        let startEdit = AsyncGate(), edited = AsyncGate()
        // The person's edit, from a task of its own as a Layout drop's is: reorder Hidden and queue its write.
        let person = Task { @MainActor in
            await startEdit.wait()
            await seams.run {
                ExplicitLayoutEdit.perform { seams.controller.setSectionOrder([a, c, b].map(\.uniqueIdentifier), for: .hidden) }
                seams.manager.writeConcealedOrderForManualEdit(in: .hidden)
            }
            edited.open()
        }
        var environment = Self.environment(seams)
        environment.read = {
            startEdit.open()
            await edited.wait()
            return Self.read(seams)
        }

        let (outcome, written) = await Self.organize(seams, environment: environment)
        await person.value
        await seams.settle(results: 1)

        #expect(outcome == .sectionChanged(moved: 0), "Organize says the section changed underneath it")
        #expect(written == nil, "and registers no undo for a write it didn't make")
        #expect(seams.results.count == 1 && seams.results.first?.wroteOrQueued == true, "the person's queued write landed")
        #expect(seams.store.recordedOrders == [[a, c, b].map(\.uniqueIdentifier)], "only the person's order was written")
        #expect(seams.tableOrders([a, c, b]))
    }

    @Test("N1: an edit committed while Organize's undo waits for the lane keeps its write, which lands after the undo")
    func editWhileTheUndoWaitsLands() async {
        let a = World.item("A", pid: 621), b = World.item("B", pid: 622)
        let seams = ConcealedWriteSeams(hidden: [b, a])
        seams.layTable([b, a])
        let keyA = seams.key(a)
        let before = seams.store.raw
        // What Organize left: A's value changed.
        seams.store.raw[keyA] = 5
        let written = OrganizeNow.Written(firstFrom: [keyA: before[keyA]], beforeTable: before, afterTable: seams.store.raw)
        let older = seams.manager.concealedWriteState.issue(for: .alwaysHidden)

        // The undo is asked for while the lane is busy.
        let hold = ConcealedLaneHold()
        await hold.take(seams.manager.repairs)
        let undoing = Task {
            await seams.run {
                await OrganizeRun.undo(written, gates: Self.open, repairs: seams.manager.repairs, environment: Self.environment(seams))
            }
        }
        await ConcealedWriteSeams.letStartedTaskWait()
        // The person reorders Hidden while it waits; the edit's write queues behind the undo.
        await seams.run {
            ExplicitLayoutEdit.perform { seams.controller.setSectionOrder([a, b].map(\.uniqueIdentifier), for: .hidden) }
            seams.manager.writeConcealedOrderForManualEdit(in: .hidden)
        }
        await ConcealedWriteSeams.letStartedTaskWait()
        #expect(seams.walks == 0, "the edit's write waits")
        await hold.release()
        let result = await undoing.value
        await seams.settle(results: 1)

        #expect(result == .done)
        #expect(!seams.manager.concealedWriteState.isCurrent(older, for: .alwaysHidden), "a write queued before the undo was asked for is superseded")
        #expect(seams.results.count == 1 && seams.results.first?.wroteOrQueued == true, "the edit's write landed after the undo")
        #expect(seams.tableOrders([a, b]), "the table holds the person's order")
    }
}
