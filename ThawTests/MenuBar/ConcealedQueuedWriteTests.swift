//
//  ConcealedQueuedWriteTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// A Layout edit's queued concealed write through its production entry point (writeConcealedOrderForManualEdit) and its
/// real re-queue, with no re-queue hook (wringer 02#6, #461): the re-queue lands the current record, stops at the cap
/// the lead signed off on 12-08, and a write in the test host never reaches the live table (N6).
@MainActor
@Suite("Concealed queued writes through the entry point (#461)", .serialized, .scratchDefaults)
struct ConcealedQueuedWriteTests {
    private typealias World = ConcealedOrderWriteWorld

    private func reorder(_ seams: ConcealedWriteSeams, _ items: [MenuBarItem]) {
        ExplicitLayoutEdit.perform { seams.controller.setSectionOrder(items.map(\.uniqueIdentifier), for: .hidden) }
    }

    @Test("The entry point queues one write of the record; a call its gates refuse supersedes nothing and queues nothing (N3)")
    func entryPointWritesTheRecordAndRefusalsSupersedeNothing() async {
        let a = World.item("A", pid: 501), b = World.item("B", pid: 502)
        let seams = ConcealedWriteSeams(hidden: [b, a])
        let pendingBefore = MenuBarItemManager.concealedEditsPending
        await seams.run { seams.manager.writeConcealedOrderForManualEdit(in: .hidden) }
        await seams.settle(results: 1)
        #expect(seams.results.count == 1 && seams.results.first?.wroteOrQueued == true)
        #expect(seams.store.recordedOrders == [[b, a].map(\.uniqueIdentifier)])
        #expect(MenuBarItemManager.concealedEditsPending == pendingBefore)

        // An older edit's write is still queued (its token is the latest). A correction-only edit's call is refused at
        // the entry's gate, so it takes no token.
        let older = seams.manager.concealedWriteState.issue(for: .hidden)
        let correctionOnly = SpacerOrderProtection()
        correctionOnly.noteCommit(SpacerAssignmentResolver.Result(record: seams.controller.record, onlyCorrectedSpacers: true), changed: true)
        await seams.run {
            SpacerOrderProtection.$current.withValue(correctionOnly) { seams.manager.writeConcealedOrderForManualEdit(in: .hidden) }
        }
        #expect(seams.manager.concealedWriteState.isCurrent(older, for: .hidden), "the refused call superseded nothing")
        await seams.settle(results: 2)
        #expect(seams.results.count == 1, "and queued nothing")
    }

    @Test("A stale queued edit's re-queue, with no hook, lands the current record, outside the apply that queued it, and leaves nothing pending")
    func realRequeueLandsTheCurrentRecord() async {
        let a = World.item("A", pid: 511), b = World.item("B", pid: 512), d = World.item("D", pid: 514)
        let seams = ConcealedWriteSeams(hidden: [b, a], visible: [d])
        let pendingBefore = MenuBarItemManager.concealedEditsPending
        // A Search move commits D into Hidden during the edit's walk, queuing no write of its own.
        seams.duringWalk[1] = { _ = ExplicitLayoutEdit.perform { seams.controller.setSection(.hidden, identifier: d.uniqueIdentifier) } }
        let report = LayoutApplyReport()

        // The edit's write is queued under an apply's task-locals; the re-queue is part of no apply (N2).
        await seams.run {
            LayoutApplyReport.$current.withValue(report) {
                EditScope.$moved.withValue([a.canonicalIdentifier]) {
                    ProfileOrderScope.$apple.withValue(AppleScope(owned: [], listed: [])) {
                        SpacerOrderProtection.$current.withValue(SpacerOrderProtection()) {
                            seams.manager.writeConcealedOrderForManualEdit(in: .hidden)
                        }
                    }
                }
            }
        }
        await seams.settle(results: 2)

        #expect(seams.walks == 2, "the stale write walked, then its re-queue")
        #expect(seams.results.first == .dropped(.sectionChanged))
        #expect(seams.results.count == 2 && seams.results.last?.wroteOrQueued == true)
        #expect(seams.hiddenRecord.contains(d.uniqueIdentifier))
        #expect(seams.store.recordedOrders == [seams.hiddenRecord], "the re-queued write wrote the current record, D included")
        #expect(seams.store.recordedApplyScopes == [false] && seams.store.recordedProtections.count == 1 && seams.store.recordedProtections[0] == nil,
                "with none of the apply's report, moved items, Apple scope or spacer protection")
        #expect(report.droppedConcealedWrites == [.hidden: .sectionChanged], "only the queued edit's own drop reached the apply")
        #expect(MenuBarItemManager.concealedEditsPending == pendingBefore)
    }

    @Test("Lead sign-off: a stale queued edit is queued again at most three times; then its result says why, and the apply sees only the first drop")
    func requeueStopsAtTheCap() async {
        let a = World.item("A", pid: 521), b = World.item("B", pid: 522), c = World.item("C", pid: 523)
        let seams = ConcealedWriteSeams(hidden: [a, b, c])
        // Each walk sees Hidden reordered under it, so each write's plan is stale (the same members at a newer revision).
        let orders = [[b, a, c], [c, b, a], [a, c, b], [b, c, a], [c, a, b]]
        for (index, order) in orders.enumerated() {
            seams.duringWalk[index + 1] = { reorder(seams, order) }
        }
        let report = LayoutApplyReport()

        await seams.run { LayoutApplyReport.$current.withValue(report) { seams.manager.writeConcealedOrderForManualEdit(in: .hidden) } }
        await seams.settle(results: 4)

        #expect(seams.walks == 4, "the edit and its three re-queues walk once each")
        #expect(seams.results == [.dropped(.sectionChanged), .dropped(.sectionChanged), .dropped(.sectionChanged), .dropped(.requeueCapReached)])
        #expect(report.droppedConcealedWrites == [.hidden: .sectionChanged], "the re-queues and the cap are part of no apply (N2)")
        #expect(seams.store.recordedOrders.isEmpty)
    }

    @Test("A member that leaves Hidden during a queued edit's walk: the rest are written, its key untouched")
    func memberLeavingDuringTheWalkWritesTheRest() async {
        let a = World.item("A", pid: 531), b = World.item("B", pid: 532), c = World.item("C", pid: 533)
        let seams = ConcealedWriteSeams(hidden: [c, b, a])
        let keyA = seams.key(a)
        let valueA = seams.store.raw[keyA]
        seams.duringWalk[1] = { _ = ExplicitLayoutEdit.perform { seams.controller.setSection(.visible, identifier: a.uniqueIdentifier) } }

        await seams.run { seams.manager.writeConcealedOrderForManualEdit(in: .hidden) }
        await seams.settle(results: 1)

        #expect(seams.results.count == 1 && seams.results.first?.wroteOrQueued == true)
        #expect(seams.store.recordedOrders == [[c, b].map(\.uniqueIdentifier)])
        #expect(seams.store.raw[keyA] == valueA && !seams.store.touchedKeys.contains(keyA))
    }

    @Test("A drop out of a concealed section writes the source's remaining order; a drop from Visible or within a section writes none")
    func crossSectionDropWritesTheSource() async {
        let a = World.item("A", pid: 541), b = World.item("B", pid: 542), c = World.item("C", pid: 543)
        let seams = ConcealedWriteSeams(hidden: [c, b, a])
        let keyA = seams.key(a)
        let valueA = seams.store.raw[keyA]
        _ = ExplicitLayoutEdit.perform { seams.controller.setSection(.visible, identifier: a.uniqueIdentifier) }

        await seams.run {
            seams.manager.writeSourceOrderAfterCrossSectionDrop(from: .visible, to: .hidden)
            seams.manager.writeSourceOrderAfterCrossSectionDrop(from: .hidden, to: .hidden)
        }
        await seams.settle(results: 1)
        #expect(seams.results.isEmpty, "neither queues a write")

        await seams.run { seams.manager.writeSourceOrderAfterCrossSectionDrop(from: .hidden, to: .visible) }
        await seams.settle(results: 1)
        #expect(seams.results.count == 1 && seams.results.first?.wroteOrQueued == true)
        #expect(seams.store.recordedOrders == [[c, b].map(\.uniqueIdentifier)], "Hidden's remaining order")
        #expect(seams.store.raw[keyA] == valueA, "the moved item's key is left alone")
    }

    @Test("N7: the re-queue says whether the entry point queued a write; the entry's gates can refuse it")
    func requeueAnswersWhetherItQueued() async {
        let a = World.item("A", pid: 561), b = World.item("B", pid: 562)
        let seams = ConcealedWriteSeams(hidden: [b, a])
        let context = MenuBarItemManager.ConcealedWriteTokenContext(
            section: .hidden,
            controllerInstallation: .override(0), // the re-queue reads only the section and its count
            expectedSectionRevision: seams.controller.sectionEditRevision(for: .hidden),
            enqueuedMembers: Set([b, a].map(\.uniqueIdentifier)),
            explicitOrder: nil,
            writeToken: nil,
            requeuesLeft: MenuBarItemManager.maxConcealedWriteRequeues
        )
        let pendingBefore = MenuBarItemManager.concealedEditsPending

        // MenuBarAgent stops honouring positions after the write's last check: the entry refuses.
        let refused = await seams.run {
            seams.manager.positionsDomainAccessCache = (false, .now + .seconds(3600))
            return seams.manager.requeueConcealedWrite(context)
        }
        #expect(!refused && MenuBarItemManager.concealedEditsPending == pendingBefore)
        await seams.settle(results: 1)
        #expect(seams.results.isEmpty, "nothing was queued")

        // Control: with the gates open it queues, and the write lands.
        let queued = await seams.run { seams.manager.requeueConcealedWrite(context) }
        await seams.settle(results: 1)
        #expect(queued && seams.results.count == 1 && seams.results.first?.wroteOrQueued == true)
    }

    @Test("N6: in the test host a write with no test store refuses before it plans or walks, so nothing reaches the live table")
    func testHostRefusesWithoutAStore() async throws {
        let a = World.item("A", pid: 551), b = World.item("B", pid: 552)
        let (manager, controller, store, _) = World.make(hidden: [b, a])
        // Checked first: a write past this point would use the store this returns.
        try #require(manager.concealedWriteDefaultStore() == nil, "the test host gives no live store")

        let seams = ConcealedWriteSeams(hidden: [b, a])
        let seamed = await seams.run { seams.manager.concealedWriteDefaultStore() }
        #expect(seamed != nil, "under the seams it's the world's")
        let provided = MenuBarPositionStoreProvider.$testStore.withValue(store) { manager.concealedWriteDefaultStore() }
        #expect(provided != nil, "and under the store provider's test store, that one")

        var walks = 0
        let result = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await manager.concealedOrderWrite(in: .hidden, pairItems: { _, cached, _ in
                    walks += 1
                    return SettledEdit.PairingList(items: cached, listed: nil)
                })
            }
        }
        #expect(result == .dropped(.refusedInTestHost))
        #expect(walks == 0 && store.recordedOrders.isEmpty)
    }
}
