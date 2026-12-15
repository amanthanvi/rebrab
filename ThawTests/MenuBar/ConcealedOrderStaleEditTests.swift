//
//  ConcealedOrderStaleEditTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import os.lock
import Testing
@testable import Thaw

/// Monotonic edit revision, per-section latest tokens, safe re-derivation on cross-section
/// drops, ABA drop-before-walk, post-walk join/replacement/reveal/lock guards, and a superseding
/// commit's invalidation for concealed order writes (wringer 02#6, Carbon 5).
@MainActor
@Suite("Concealed order stale edits", .serialized, .scratchDefaults)
struct ConcealedOrderStaleEditTests {
    private typealias World = ConcealedOrderWriteWorld

    private func makeItem(_ name: String, pid: pid_t = 200, x: CGFloat = 900) -> MenuBarItem {
        World.item(name, pid: pid, x: x)
    }

    private func makeController(hidden items: [MenuBarItem], visible: [MenuBarItem] = []) -> RebrabSectionController {
        World.controller(hidden: items, visible: visible)
    }

    private func makeWorld(hidden items: [MenuBarItem], visible: [MenuBarItem] = []) -> (
        manager: MenuBarItemManager,
        controller: RebrabSectionController,
        store: World.Store,
        permitted: PermittedPositionStore
    ) {
        World.make(hidden: items, visible: visible)
    }

    // MARK: Cross-section drop & unrelated section edits (Opus #12, Carbon 5 #1)

    @Test("Cross-section drop preserves remaining Hidden order and never touches moved item's key; unrelated Visible edits do not drop Hidden")
    func crossSectionDropPreservesRemainingHiddenOrderAndNeverTouchesMovedKey() async {
        let itemA = makeItem("A", pid: 201)
        let itemB = makeItem("B", pid: 202)
        let itemC = makeItem("C", pid: 203)
        let itemV = makeItem("V", pid: 204)
        let (manager, controller, store, permitted) = makeWorld(hidden: [itemC, itemB, itemA], visible: [itemV])

        let keyA = "status:com.example.a::A"
        let initialWeightA = store.raw[keyA]
        let revisionAtEnqueue = controller.sectionEditRevision(for: .hidden)
        let membersAtEnqueue = Set([itemC, itemB, itemA].map(\.uniqueIdentifier))
        let token = manager.concealedWriteState.issue(for: .hidden)

        // Move A out of Hidden while the Hidden reorder [C, B, A] is queued; also mutate Visible during itemsToPair.
        _ = ExplicitLayoutEdit.perform {
            controller.setSection(.visible, identifier: itemA.uniqueIdentifier)
        }

        let wrote = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await manager.writeConcealedOrderNow(
                    in: .hidden,
                    store: permitted,
                    expectedControllerInstallation: manager.rulesControllerInstallation,
                    expectedSectionRevision: revisionAtEnqueue,
                    expectedMembers: membersAtEnqueue,
                    writeToken: token,
                    pairItems: { _, cached, _ in
                        // Unrelated edit in Visible during itemsToPair must NOT drop Hidden's reorder.
                        ExplicitLayoutEdit.perform {
                            controller.setSectionOrder([itemA.uniqueIdentifier, itemV.uniqueIdentifier], for: .visible)
                        }
                        return SettledEdit.PairingList(items: cached, listed: nil)
                    }
                )
            }
        }

        #expect(wrote)
        #expect(store.recordedOrders == [[itemC.uniqueIdentifier, itemB.uniqueIdentifier]])
        #expect(store.raw[keyA] == initialWeightA, "moved-out item A's table key must never be touched")
        #expect(!store.touchedKeys.contains(keyA))
    }

    // MARK: ABA round trip drops before itemsToPair (M14, M15)

    @Test("Hidden -> Visible -> Hidden ABA round trip drops stale queued edit BEFORE itemsToPair starts")
    func hiddenVisibleHiddenABARoundTripDropsStaleQueuedEditBeforeWalk() async {
        let itemA = makeItem("A", pid: 201)
        let itemB = makeItem("B", pid: 202)
        let itemC = makeItem("C", pid: 203)
        let (manager, controller, store, permitted) = makeWorld(hidden: [itemC, itemB, itemA])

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

    // MARK: Post-walk join, controller replacement, reveal, and a superseding commit (M16, Carbon 5)

    @Test("Post-walk member join, controller replacement or reveal drops a stale write; a superseding commit doesn't")
    func postWalkMemberJoinOrControllerReplacementDropsWrite() async {
        let itemA = makeItem("A", pid: 201)
        let itemB = makeItem("B", pid: 202)
        let itemD = makeItem("D", pid: 204)
        let (manager, controller, store, permitted) = makeWorld(hidden: [itemB, itemA], visible: [itemD])

        // 1. Member D joins Hidden during itemsToPair -> stale write returns false and touches no table key.
        let token1 = manager.concealedWriteState.issue(for: .hidden)
        let rev1 = controller.sectionEditRevision(for: .hidden)
        let joinWrote = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await manager.writeConcealedOrderNow(
                    in: .hidden,
                    store: permitted,
                    expectedControllerInstallation: manager.rulesControllerInstallation,
                    expectedSectionRevision: rev1,
                    writeToken: token1,
                    requeuesLeft: 0,
                    pairItems: { _, cached, _ in
                        _ = ExplicitLayoutEdit.perform {
                            controller.setSection(.hidden, identifier: itemD.uniqueIdentifier)
                        }
                        return SettledEdit.PairingList(items: cached, listed: nil)
                    }
                )
            }
        }
        #expect(!joinWrote)
        #expect(store.recordedOrders.isEmpty)

        // 2. Controller replaced before write -> dropped by the installation guard before itemsToPair (#488).
        let replacementController = makeController(hidden: [itemB, itemA], visible: [itemD])
        let earlier = RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            manager.rulesControllerInstallation
        }
        let token2 = manager.concealedWriteState.issue(for: .hidden)
        let rev2 = controller.sectionEditRevision(for: .hidden)
        var replacementPairCalls = 0
        let replacedWrote = await RulesController.$override.withValue(RulesController.Box(controller: replacementController)) {
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await manager.writeConcealedOrderNow(
                    in: .hidden,
                    store: permitted,
                    expectedControllerInstallation: earlier,
                    expectedSectionRevision: rev2,
                    writeToken: token2,
                    pairItems: { _, cached, _ in
                        replacementPairCalls += 1
                        return SettledEdit.PairingList(items: cached, listed: nil)
                    }
                )
            }
        }
        #expect(!replacedWrote)
        #expect(replacementPairCalls == 0)

        // 3. Always Hidden revealed during itemsToPair also exposes Hidden -> dropped.
        let token3 = manager.concealedWriteState.issue(for: .hidden)
        let rev3 = controller.sectionEditRevision(for: .hidden)
        let revealedWrote = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await manager.writeConcealedOrderNow(
                    in: .hidden,
                    store: permitted,
                    expectedControllerInstallation: manager.rulesControllerInstallation,
                    expectedSectionRevision: rev3,
                    writeToken: token3,
                    pairItems: { _, cached, _ in
                        controller.show(.alwaysHidden)
                        return SettledEdit.PairingList(items: cached, listed: nil)
                    }
                )
            }
        }
        #expect(!revealedWrote)
        controller.hideRevealedSections()

        // 4. A whole new layout's commit (noteSupersedingLayoutCommitted) leaves a queued manual write, which writes the
        // record (SF-1, lead ruling (a) of 12-08); only a later edit's token or Organize's undo supersedes one.
        manager.positionsDomainAccessCache = (true, .now + .seconds(3600))
        let token4 = manager.concealedWriteState.issue(for: .hidden)
        let rev4 = controller.sectionEditRevision(for: .hidden)
        manager.noteSupersedingLayoutCommitted()
        let keptWrote = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await manager.writeConcealedOrderNow(
                    in: .hidden,
                    store: permitted,
                    expectedControllerInstallation: manager.rulesControllerInstallation,
                    expectedSectionRevision: rev4,
                    writeToken: token4,
                    pairItems: { _, cached, _ in SettledEdit.PairingList(items: cached, listed: nil) }
                )
            }
        }
        #expect(keptWrote)
        #expect(store.recordedOrders.count == 1, "only part 4's write landed")
    }

    // MARK: Explicit Organize order (order != nil)

    @Test("Explicit Organize order writes when revision matches (preserving WalkedScope) and drops on concurrent edit")
    func explicitOrganizeOrderWritesWhenRevisionMatchesAndDropsOnConcurrentEdit() async {
        let itemA = makeItem("A", pid: 201)
        let itemB = makeItem("B", pid: 202)
        let itemC = makeItem("C", pid: 203)
        let (manager, controller, store, permitted) = makeWorld(hidden: [itemC, itemB, itemA])
        let explicitOrder = [itemA.uniqueIdentifier, itemB.uniqueIdentifier, itemC.uniqueIdentifier]

        // 1. Positive case: revision matches -> writes explicitOrder under WalkedScope.
        let wrote = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await manager.writeConcealedOrderNow(
                    in: .hidden,
                    order: explicitOrder,
                    store: permitted,
                    pairItems: { _, cached, _ in
                        SettledEdit.PairingList(items: cached, listed: WalkedScope.Listed(cached))
                    }
                )
            }
        }
        #expect(wrote)
        #expect(store.recordedOrders == [explicitOrder])
        #expect(store.recordedWalkedScopeActive == [true])

        // 2. Concurrent edit during itemsToPair -> explicit order drops cleanly.
        let dropped = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await manager.writeConcealedOrderNow(
                    in: .hidden,
                    order: [itemB.uniqueIdentifier, itemC.uniqueIdentifier],
                    store: permitted,
                    pairItems: { _, cached, _ in
                        _ = ExplicitLayoutEdit.perform {
                            controller.setSection(.visible, identifier: itemA.uniqueIdentifier)
                        }
                        return SettledEdit.PairingList(items: cached, listed: WalkedScope.Listed(cached))
                    }
                )
            }
        }
        #expect(!dropped)
        #expect(store.recordedOrders.count == 1)
    }
}
