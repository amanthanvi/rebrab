//
//  ConcealedOrderStaleEditTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import os.lock
import Testing
@testable import Thaw

/// Monotonic edit revision, per-section latest tokens, safe re-derivation on cross-section
/// drops, ABA drop-before-walk, a reveal during the walk and an explicit Organize order for
/// concealed order writes (wringer 02#6, Carbon 5).
@MainActor
@Suite("Concealed order stale edits", .serialized, .scratchDefaults)
struct ConcealedOrderStaleEditTests {
    private typealias World = ConcealedOrderWriteWorld

    // MARK: Cross-section drop & unrelated section edits (Opus #12, Carbon 5 #1)

    @Test("Cross-section drop preserves remaining Hidden order and never touches moved item's key; unrelated Visible edits do not drop Hidden")
    func crossSectionDropPreservesRemainingHiddenOrderAndNeverTouchesMovedKey() async {
        let itemA = World.item("A", pid: 201)
        let itemB = World.item("B", pid: 202)
        let itemC = World.item("C", pid: 203)
        let itemV = World.item("V", pid: 204)
        let seams = ConcealedWriteSeams(hidden: [itemC, itemB, itemA], visible: [itemV])
        let (manager, controller, store) = (seams.manager, seams.controller, seams.store)

        let keyA = "status:com.example.a::A"
        let initialWeightA = store.raw[keyA]
        let revisionAtEnqueue = controller.sectionEditRevision(for: .hidden)
        let membersAtEnqueue = Set([itemC, itemB, itemA].map(\.uniqueIdentifier))
        let token = manager.concealedWriteState.issue(for: .hidden)

        // Move A out of Hidden while the Hidden reorder [C, B, A] is queued; also mutate Visible during itemsToPair.
        _ = ExplicitLayoutEdit.perform {
            controller.setSection(.visible, identifier: itemA.uniqueIdentifier)
        }

        // Unrelated edit in Visible during itemsToPair must NOT drop Hidden's reorder.
        seams.duringWalk[1] = {
            ExplicitLayoutEdit.perform {
                controller.setSectionOrder([itemA.uniqueIdentifier, itemV.uniqueIdentifier], for: .visible)
            }
        }
        let wrote = await seams.run {
            await manager.writeConcealedOrderNow(
                in: .hidden,
                expectedControllerInstallation: manager.rulesControllerInstallation,
                expectedSectionRevision: revisionAtEnqueue,
                expectedMembers: membersAtEnqueue,
                writeToken: token
            )
        }

        #expect(wrote)
        #expect(store.recordedOrders == [[itemC.uniqueIdentifier, itemB.uniqueIdentifier]])
        #expect(store.raw[keyA] == initialWeightA, "moved-out item A's table key must never be touched")
        #expect(!store.touchedKeys.contains(keyA))
    }

    // MARK: ABA round trip drops before itemsToPair (M14, M15)

    @Test("Hidden -> Visible -> Hidden ABA round trip drops stale queued edit BEFORE itemsToPair starts")
    func hiddenVisibleHiddenABARoundTripDropsStaleQueuedEditBeforeWalk() async {
        let itemA = World.item("A", pid: 201)
        let itemB = World.item("B", pid: 202)
        let itemC = World.item("C", pid: 203)
        let (manager, controller, store, permitted) = World.make(hidden: [itemC, itemB, itemA])

        let revisionAtEnqueue = controller.sectionEditRevision(for: .hidden)
        let token = manager.concealedWriteState.issue(for: .hidden)

        // ABA round trip: A leaves Hidden, then returns to Hidden with identical order [C, B, A] at a newer revision.
        ExplicitLayoutEdit.perform {
            controller.setSection(.visible, identifier: itemA.uniqueIdentifier)
            controller.setSection(.hidden, identifier: itemA.uniqueIdentifier)
            controller.setSectionOrder([itemC.uniqueIdentifier, itemB.uniqueIdentifier, itemA.uniqueIdentifier], for: .hidden)
        }
        #expect(controller.sectionItemOrder[.hidden] == [itemC.uniqueIdentifier, itemB.uniqueIdentifier, itemA.uniqueIdentifier])
        #expect(controller.sectionEditRevision(for: .hidden) != revisionAtEnqueue)

        var pairCalls = 0
        let requeues = OSAllocatedUnfairLock(initialState: [MenuBarSection.Name]())
        let wrote = await MenuBarItemManager.$concealedWriteRequeueForTesting.withValue({ section in requeues.withLock { $0.append(section) } }) {
            await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
                await ExplicitLayoutEdit.$isActive.withValue(true) {
                    await manager.writeConcealedOrderNow(
                        in: .hidden,
                        store: permitted,
                        expectedControllerInstallation: manager.rulesControllerInstallation,
                        expectedSectionRevision: revisionAtEnqueue,
                        writeToken: token,
                        pairItems: { _, cached, _ in
                            pairCalls += 1
                            return SettledEdit.PairingList(items: cached, listed: nil)
                        }
                    )
                }
            }
        }

        #expect(!wrote)
        #expect(pairCalls == 0, "stale ABA edit must drop in Stage 1 BEFORE itemsToPair starts")
        #expect(store.recordedOrders.isEmpty)
        #expect(requeues.withLock { $0 } == [.hidden], "the round trip queued no write of its own, so the stale one queues a fresh one")
    }

    // MARK: A reveal during the walk (M16, Carbon 5)

    @Test("Always Hidden revealed during the walk exposes Hidden too, so the stale Hidden write is dropped")
    func alwaysHiddenRevealedDuringTheWalkDropsWrite() async {
        let seams = ConcealedWriteSeams(
            hidden: [World.item("B", pid: 202), World.item("A", pid: 201)], visible: [World.item("D", pid: 204)]
        )
        let (manager, controller) = (seams.manager, seams.controller)
        let token = manager.concealedWriteState.issue(for: .hidden)
        let revision = controller.sectionEditRevision(for: .hidden)
        seams.duringWalk[1] = { controller.show(.alwaysHidden) }
        let revealedWrote = await seams.run {
            await manager.writeConcealedOrderNow(
                in: .hidden,
                expectedControllerInstallation: manager.rulesControllerInstallation,
                expectedSectionRevision: revision,
                writeToken: token
            )
        }
        #expect(!revealedWrote)
        #expect(seams.walks == 1 && seams.store.recordedOrders.isEmpty)
        controller.hideRevealedSections()
    }

    // MARK: Explicit Organize order (order != nil)

    @Test("Explicit Organize order writes when revision matches (preserving WalkedScope) and drops on concurrent edit")
    func explicitOrganizeOrderWritesWhenRevisionMatchesAndDropsOnConcurrentEdit() async {
        let itemA = World.item("A", pid: 201)
        let itemB = World.item("B", pid: 202)
        let itemC = World.item("C", pid: 203)
        let seams = ConcealedWriteSeams(hidden: [itemC, itemB, itemA])
        let (manager, controller, store) = (seams.manager, seams.controller, seams.store)
        let explicitOrder = [itemA.uniqueIdentifier, itemB.uniqueIdentifier, itemC.uniqueIdentifier]

        // 1. Positive case: revision matches -> writes explicitOrder under WalkedScope.
        let wrote = await seams.run {
            await manager.writeConcealedOrderNow(in: .hidden, order: explicitOrder, pairItems: { _, cached, _ in
                SettledEdit.PairingList(items: cached, listed: WalkedScope.Listed(cached))
            })
        }
        #expect(wrote)
        #expect(store.recordedOrders == [explicitOrder])
        #expect(store.recordedWalkedScopeActive == [true])

        // 2. Concurrent edit during itemsToPair -> explicit order drops cleanly.
        seams.duringWalk[1] = {
            _ = ExplicitLayoutEdit.perform { controller.setSection(.visible, identifier: itemA.uniqueIdentifier) }
        }
        let dropped = await seams.run {
            await manager.writeConcealedOrderNow(in: .hidden, order: [itemB.uniqueIdentifier, itemC.uniqueIdentifier])
        }
        #expect(!dropped)
        #expect(store.recordedOrders.count == 1)
    }
}
