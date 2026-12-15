//
//  ConcealedOrderRequeueAndSpacerTests.swift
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

/// The stale-write rules as main seats them: a queued edit that drops while its token is still the latest queues one
/// fresh write (Settlement 3), revisions follow the spacer-resolved record, a superseding commit leaves queued
/// writes, and #412's spacer rules hold inside the concealed write (wringer 02#6).
@MainActor
@Suite("Concealed order re-queue and spacer rules", .serialized, .scratchDefaults)
struct ConcealedOrderRequeueAndSpacerTests {
    private typealias World = ConcealedOrderWriteWorld

    /// What one queued write did: whether it wrote, how often it walked, and the re-queues it asked for.
    private struct Run {
        var wrote = false
        var walks = 0
        var requeues: [MenuBarSection.Name] = []
    }

    /// Runs a queued manual write for Hidden under controller, as writeConcealedOrderForManualEdit would, with
    /// `duringWalk` run while it walks, and records the re-queues it asks for instead of queuing them.
    private func runQueuedWrite(
        manager: MenuBarItemManager,
        controller: RebrabSectionController,
        store: PermittedPositionStore,
        revision: UInt64,
        members: Set<String>,
        token: UInt64,
        requeuesLeft: Int = MenuBarItemManager.maxConcealedWriteRequeues,
        duringWalk: @escaping @MainActor () -> Void = {}
    ) async -> Run {
        let requeues = OSAllocatedUnfairLock(initialState: [MenuBarSection.Name]())
        var walks = 0
        let wrote = await MenuBarItemManager.$concealedWriteRequeueForTesting.withValue({ section in
            requeues.withLock { $0.append(section) }
        }) {
            await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
                await ExplicitLayoutEdit.$isActive.withValue(true) {
                    await manager.writeConcealedOrderNow(
                        in: .hidden,
                        store: store,
                        expectedControllerInstallation: manager.rulesControllerInstallation,
                        expectedSectionRevision: revision,
                        expectedMembers: members,
                        writeToken: token,
                        requeuesLeft: requeuesLeft,
                        pairItems: { _, cached, _ in
                            walks += 1
                            duringWalk()
                            return SettledEdit.PairingList(items: cached, listed: nil)
                        }
                    )
                }
            }
        }
        return Run(wrote: wrote, walks: walks, requeues: requeues.withLock { $0 })
    }

    @Test("A queued write that drops while its token is still the latest queues one fresh write, before or after its walk")
    func staleWriteWithLatestTokenRequeuesOnce() async throws {
        let itemA = World.item("A", pid: 301), itemB = World.item("B", pid: 302), itemD = World.item("D", pid: 304)

        // Stage 1: a newcomer joins Hidden through a path that queues no write (a Search move commits the section only).
        let (manager, controller, store, permitted) = World.make(hidden: [itemB, itemA], visible: [itemD])
        let members = Set([itemB, itemA].map(\.uniqueIdentifier))
        let revision = controller.sectionEditRevision(for: .hidden)
        let token = manager.concealedWriteState.issue(for: .hidden)
        _ = ExplicitLayoutEdit.perform { controller.setSection(.hidden, identifier: itemD.uniqueIdentifier) }
        let joined = await runQueuedWrite(manager: manager, controller: controller, store: permitted, revision: revision, members: members, token: token)
        #expect(!joined.wrote && joined.walks == 0, "the stale plan never starts the walk")
        #expect(joined.requeues == [.hidden], "no newer write was queued, so the edit isn't lost")
        #expect(store.recordedOrders.isEmpty)

        // Stage 3: the newcomer joins during the walk, which didn't pair it.
        let (manager3, controller3, store3, permitted3) = World.make(hidden: [itemB, itemA], visible: [itemD])
        let token3 = manager3.concealedWriteState.issue(for: .hidden)
        let inWalk = await runQueuedWrite(
            manager: manager3, controller: controller3, store: permitted3,
            revision: controller3.sectionEditRevision(for: .hidden), members: members, token: token3
        ) {
            _ = ExplicitLayoutEdit.perform { controller3.setSection(.hidden, identifier: itemD.uniqueIdentifier) }
        }
        #expect(!inWalk.wrote && inWalk.walks == 1)
        #expect(inWalk.requeues == [.hidden])
        #expect(store3.recordedOrders.isEmpty)

        // A newer write already queued for Hidden: the stale one drops on its token and queues nothing.
        let (manager2, controller2, _, permitted2) = World.make(hidden: [itemB, itemA], visible: [itemD])
        let staleToken = manager2.concealedWriteState.issue(for: .hidden)
        let revision2 = controller2.sectionEditRevision(for: .hidden)
        #expect(ExplicitLayoutEdit.perform { controller2.setSection(.hidden, identifier: itemD.uniqueIdentifier) })
        _ = manager2.concealedWriteState.issue(for: .hidden)
        let superseded = await runQueuedWrite(manager: manager2, controller: controller2, store: permitted2, revision: revision2, members: members, token: staleToken)
        #expect(!superseded.wrote && superseded.walks == 0 && superseded.requeues.isEmpty)

        // A write whose edit has no re-queues left (the cap) queues nothing.
        let (manager4, controller4, _, permitted4) = World.make(hidden: [itemB, itemA], visible: [itemD])
        let token4 = manager4.concealedWriteState.issue(for: .hidden)
        let revision4 = controller4.sectionEditRevision(for: .hidden)
        #expect(ExplicitLayoutEdit.perform { controller4.setSection(.hidden, identifier: itemD.uniqueIdentifier) })
        let once = await runQueuedWrite(
            manager: manager4, controller: controller4, store: permitted4, revision: revision4, members: members, token: token4, requeuesLeft: 0
        )
        #expect(!once.wrote && once.requeues.isEmpty)
    }

    @Test("A correction-only spacer edit that empties a spacer out of Hidden re-queues the waiting write instead of losing it")
    func spacerCorrectionDuringQueuedWriteRequeues() async throws {
        let spacer = try LayoutEditorWorld.spacer()
        let itemA = World.item("A", pid: 311), itemB = World.item("B", pid: 312)
        let (manager, controller, store, permitted) = World.make(hidden: [itemB, spacer, itemA])
        let members = Set([itemB, itemA].map(\.uniqueIdentifier))
        #expect(controller.record.members(of: .hidden).contains(spacer.uniqueIdentifier), "set up outside an explicit edit, so not corrected")
        let revision = controller.sectionEditRevision(for: .hidden)
        let token = manager.concealedWriteState.issue(for: .hidden)

        // An explicit edit that changes nothing but strips the spacer (#412): Hidden's record moves, its non-spacer
        // members don't, and scheduleSectionOrderApply queues no write for a correction-only edit.
        ExplicitLayoutEdit.perform {
            controller.setSectionOrder([itemB.uniqueIdentifier, spacer.uniqueIdentifier, itemA.uniqueIdentifier], for: .hidden)
            #expect(SpacerOrderProtection.current?.onlyCorrection == true)
        }
        #expect(!controller.record.members(of: .hidden).contains(spacer.uniqueIdentifier))
        #expect(controller.sectionEditRevision(for: .hidden) != revision)

        let run = await runQueuedWrite(manager: manager, controller: controller, store: permitted, revision: revision, members: members, token: token)
        #expect(!run.wrote && run.walks == 0)
        #expect(run.requeues == [.hidden], "the person's earlier Hidden reorder gets a fresh write")
        #expect(store.recordedOrders.isEmpty)
    }

    @Test("A layout edit's revision follows the spacer-resolved record: a refused spacer move into Hidden moves nothing")
    func revisionFollowsTheSpacerResolvedRecord() throws {
        let spacer = try LayoutEditorWorld.spacer()
        let itemA = World.item("A", pid: 321), itemB = World.item("B", pid: 322), itemV = World.item("V", pid: 323)
        let controller = World.controller(hidden: [itemB, itemA], visible: [itemV, spacer])
        let hiddenBefore = controller.sectionEditRevision(for: .hidden)

        // The resolver keeps the spacer in Visible, so Hidden's resolved members don't change and its revision stays.
        #expect(!ExplicitLayoutEdit.perform { controller.setSection(.hidden, identifier: spacer.uniqueIdentifier) })
        #expect(controller.section(for: spacer.uniqueIdentifier) == .visible)
        #expect(controller.sectionEditRevision(for: .hidden) == hiddenBefore, "a refused spacer move leaves Hidden's revision")

        // Control: a real Hidden reorder moves Hidden's revision and only Hidden's.
        let visibleBefore = controller.sectionEditRevision(for: .visible)
        ExplicitLayoutEdit.perform { controller.setSectionOrder([itemA.uniqueIdentifier, itemB.uniqueIdentifier], for: .hidden) }
        #expect(controller.sectionEditRevision(for: .hidden) != hiddenBefore)
        #expect(controller.sectionEditRevision(for: .visible) == visibleBefore)
    }

    @Test("A superseding layout commit leaves a queued concealed write, which re-derives from the record and lands (SF-1)")
    func supersedingCommitLeavesQueuedWrites() async {
        let itemA = World.item("A", pid: 331), itemB = World.item("B", pid: 332)
        let (manager, controller, store, permitted) = World.make(hidden: [itemB, itemA])
        let members = Set([itemB, itemA].map(\.uniqueIdentifier))
        let revision = controller.sectionEditRevision(for: .hidden)
        let initial = store.raw

        // Control: the same queued write lands when nothing supersedes it.
        let landed = await runQueuedWrite(
            manager: manager, controller: controller, store: permitted, revision: revision, members: members,
            token: manager.concealedWriteState.issue(for: .hidden)
        )
        #expect(landed.wrote && landed.walks == 1)

        // A swap, profile apply, restore, Rebuild or reset commits through noteSupersedingLayoutCommitted, which no longer
        // supersedes the queued write: it lands (lead ruling (a), 12-08). The table is put back first, so it has keys to change.
        store.raw = initial
        let token = manager.concealedWriteState.issue(for: .hidden)
        manager.noteSupersedingLayoutCommitted()
        #expect(manager.concealedWriteState.isCurrent(token, for: .hidden))
        let kept = await runQueuedWrite(manager: manager, controller: controller, store: permitted, revision: revision, members: members, token: token)
        #expect(kept.wrote && kept.walks == 1 && kept.requeues.isEmpty)
        #expect(store.recordedOrders.count == 2)
    }

    @Test("A concealed write under a correction-only spacer edit is skipped before it walks")
    func correctionOnlyEditSkipsTheWrite() async {
        let itemA = World.item("A", pid: 341), itemB = World.item("B", pid: 342)
        let (manager, controller, store, permitted) = World.make(hidden: [itemB, itemA])
        let members = Set([itemB, itemA].map(\.uniqueIdentifier))
        let revision = controller.sectionEditRevision(for: .hidden)

        let correctionOnly = SpacerOrderProtection()
        correctionOnly.noteCommit(SpacerAssignmentResolver.Result(record: controller.record, onlyCorrectedSpacers: true), changed: true)
        #expect(correctionOnly.onlyCorrection)
        let skipped = await SpacerOrderProtection.$current.withValue(correctionOnly) {
            await runQueuedWrite(
                manager: manager, controller: controller, store: permitted, revision: revision, members: members,
                token: manager.concealedWriteState.issue(for: .hidden)
            )
        }
        #expect(!skipped.wrote && skipped.walks == 0)

        // Control: an edit that changed the arrangement writes.
        let changed = SpacerOrderProtection()
        changed.noteCommit(SpacerAssignmentResolver.Result(record: controller.record), changed: true)
        let wrote = await SpacerOrderProtection.$current.withValue(changed) {
            await runQueuedWrite(
                manager: manager, controller: controller, store: permitted, revision: revision, members: members,
                token: manager.concealedWriteState.issue(for: .hidden)
            )
        }
        #expect(wrote.wrote)
        #expect(store.recordedOrders.count == 1)
    }

    @Test("Spacers never join a concealed order, and the write runs under a child of the edit's spacer protection")
    func spacersStayOutAndTheWriteCarriesAChildProtection() async throws {
        let spacer = try LayoutEditorWorld.spacer()
        let itemA = World.item("A", pid: 351), itemC = World.item("C", pid: 353)
        let (manager, controller, store, permitted) = World.make(hidden: [itemC, spacer, itemA])
        #expect(controller.sectionItemOrder[.hidden] == [itemC, spacer, itemA].map(\.uniqueIdentifier))

        let edit = SpacerOrderProtection()
        let protectedID = UUID()
        edit.protect([protectedID])
        let run = await SpacerOrderProtection.$current.withValue(edit) {
            await runQueuedWrite(
                manager: manager, controller: controller, store: permitted,
                revision: controller.sectionEditRevision(for: .hidden),
                members: Set([itemC, itemA].map(\.uniqueIdentifier)),
                token: manager.concealedWriteState.issue(for: .hidden)
            )
        }
        #expect(run.wrote)
        #expect(store.recordedOrders == [[itemC.uniqueIdentifier, itemA.uniqueIdentifier]], "the spacer is left out of the order")
        let used = try #require(store.recordedProtections.last ?? nil)
        #expect(used !== edit, "the write runs under its own child, so its decisions stay out of the edit's")
        #expect(used.protectedIDs == [protectedID], "and the child carries the edit's protected spacers")
    }
}
