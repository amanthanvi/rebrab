//
//  MenuBarItemManager+ConcealedOrderWrite.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension MenuBarItemManager {
    /// Concealed-section writes Layout edits started that haven't landed yet.
    static var concealedEditsPending = 0

    /// Supersedes any older queued manual concealed-order write for sections (see ConcealedWriteTokenState).
    func invalidateConcealedWrites(
        for sections: [MenuBarSection.Name] = [.hidden, .alwaysHidden],
        unlessNewerThan snapshot: [MenuBarSection.Name: UInt64]? = nil
    ) {
        concealedWriteState.invalidate(sections: sections, unlessNewerThan: snapshot)
    }

    /// The pairing a concealed write walks the bar with (itemsToPair live; a test passes its own).
    typealias ConcealedOrderPairer = @MainActor (
        _ ordered: [MenuBarItem],
        _ cached: [MenuBarItem],
        _ store: PermittedPositionStore
    ) async -> SettledEdit.PairingList?

    /// Nothing restores a concealed section on reveal in Manual, so an explicit Layout edit writes its weights now.
    /// Under Rebrab's controller a concealed section is never drawn in Standard, so the edit writes them now in
    /// every arrangement mode. A live section is left to the edit's own move, and Thaw's Automatic to its reveal restore.
    /// Returns whether it queued a write: its gates may refuse one (N7).
    @discardableResult
    func writeConcealedOrderForManualEdit(
        in section: MenuBarSection.Name,
        requeuesLeft: Int = maxConcealedWriteRequeues
    ) -> Bool {
        // The gates prepare checks that don't depend on the lane run before the token is issued, so a write that would
        // skip there never supersedes an older one still pending (N3).
        guard writesConcealedOrderNow, ExplicitLayoutEdit.isActive, section != .visible,
              SpacerOrderProtection.current?.onlyCorrection != true,
              !menuBarAgentIgnoresPreferredPositions,
              let controller = rulesController,
              let installation = rulesControllerInstallation
        else { return false }
        let token = concealedWriteState.issue(for: section)
        let enqueuedSectionRevision = controller.sectionEditRevision(for: section)
        let enqueuedMembers = deriveConcealedOrderPlan(for: section, explicitOrder: nil, on: controller).members
        // Pending until it lands, so a swap or a swap back waits for it (SwapEnvironment.layoutEditPending).
        Self.concealedEditsPending += 1
        // Queued at user priority on the lane, like every Layout edit's write.
        Task { @MainActor [weak self] in
            defer { Self.concealedEditsPending -= 1 }
            let result = await ExplicitLayoutEdit.$isActive.withValue(true) {
                await self?.concealedOrderWrite(
                    in: section,
                    expectedControllerInstallation: installation,
                    expectedSectionRevision: enqueuedSectionRevision,
                    expectedMembers: enqueuedMembers,
                    writeToken: token,
                    requeuesLeft: requeuesLeft
                ) ?? .skipped
            }
            Self.noteQueuedConcealedWrite(result, in: section)
        }
        return true
    }

    /// After a drop moved items from source to target: a concealed source's remaining members get their order written
    /// from the record, so the person's order there isn't lost; the moved items' keys are left alone (design §4.1). The
    /// entry point refuses Visible, a live section, itself.
    func writeSourceOrderAfterCrossSectionDrop(from source: MenuBarSection.Name, to target: MenuBarSection.Name) {
        guard source != target else { return }
        writeConcealedOrderForManualEdit(in: source)
    }

    /// The list an explicit concealed write pairs from: cached, or when the store pairs one of ordered by its place
    /// on the bar, a fresh walk plus every cached item it doesn't list, with only the walk's as drawn (SettledEdit);
    /// nil when that walk fails.
    func itemsToPair(
        _ ordered: [MenuBarItem],
        cached: [MenuBarItem],
        store: PermittedPositionStore
    ) async -> SettledEdit.PairingList? {
        await SettledEdit.pairingList(
            cached,
            walkIf: store.needsFreshWalk(for: ordered),
            walk: SettledEdit.freshWalk(for: ordered)
        )
    }

    /// - Parameter order: The order to write, the record's by default; Organize passes its target (MB-SEC-038), and the
    ///   section revision it read with the record as expectedSectionRevision.
    /// - Parameter store: The store to write, an explicit Layout edit's by default (tests pass one over a fake table).
    /// - Returns: whether it wrote, or handed the order to a queued write (ruling R). Under a landing
    ///   (SwapLandingReport) each reason it didn't is noted for the arriving items.
    @discardableResult
    func writeConcealedOrderNow(
        in section: MenuBarSection.Name,
        order: [String]? = nil,
        store: PermittedPositionStore? = nil,
        expectedControllerInstallation: ControllerInstallation? = nil,
        expectedSectionRevision: UInt64? = nil,
        expectedMembers: Set<String>? = nil,
        writeToken: UInt64? = nil,
        requeuesLeft: Int = maxConcealedWriteRequeues,
        pairItems: ConcealedOrderPairer? = nil
    ) async -> Bool {
        await concealedOrderWrite(
            in: section,
            order: order,
            store: store,
            expectedControllerInstallation: expectedControllerInstallation,
            expectedSectionRevision: expectedSectionRevision,
            expectedMembers: expectedMembers,
            writeToken: writeToken,
            requeuesLeft: requeuesLeft,
            pairItems: pairItems
        ).wroteOrQueued
    }

    /// writeConcealedOrderNow, answering what it did.
    func concealedOrderWrite(
        in section: MenuBarSection.Name,
        order: [String]? = nil,
        store: PermittedPositionStore? = nil,
        expectedControllerInstallation: ControllerInstallation? = nil,
        expectedSectionRevision: UInt64? = nil,
        expectedMembers: Set<String>? = nil,
        writeToken: UInt64? = nil,
        requeuesLeft: Int = maxConcealedWriteRequeues,
        pairItems: ConcealedOrderPairer? = nil
    ) async -> ConcealedWriteResult {
        guard let resolvedStore = store ?? concealedWriteDefaultStore() else {
            MenuBarItemManager.diagLog.debug("Concealed order write refused: the test host gave it no test store")
            return .dropped(.refusedInTestHost)
        }
        guard let prepared = prepareConcealedOrderWrite(
            in: section,
            order: order,
            expectedControllerInstallation: expectedControllerInstallation,
            expectedSectionRevision: expectedSectionRevision,
            expectedMembers: expectedMembers,
            writeToken: writeToken,
            requeuesLeft: requeuesLeft
        ) else {
            return .skipped
        }
        let pairer = pairItems ?? concealedWriteDefaultPairer()
        var lane = ConcealedLaneOutcome(drop: .cannotWriteNow)
        let changed = await repairs.writeNow(.manualLayoutEdit, cause: .userEdit) { permit -> [String] in
            lane = await runConcealedOrderWriteInLane(context: prepared.context, store: resolvedStore, pairer: pairer, permit: permit)
            return lane.changed
        }
        if changed == nil { lane.drop = .cannotWriteNow }
        if let drop = lane.drop {
            return finishDroppedConcealedWrite(drop, requeue: lane.requeue, context: prepared.context)
        }
        // Ruling R: the newcomer's write is queued whether or not the paired members' write changed anything. A writer
        // with no token has every re-queue left, so only the entry's gates can refuse it (N7).
        let queued = lane.newcomerQueued && requeueConcealedWrite(prepared.context)
        guard let changed, !changed.isEmpty,
              let currentController = rulesController,
              rulesControllerInstallation == prepared.context.controllerInstallation
        else {
            if queued { return .wroteThenQueued([]) }
            SwapLandingReport.noteSkipped(String(localized: "the order couldn’t be written"), items: SwapWriteScope.arriving)
            return .wrote([])
        }
        commitPreferredPositionWrite(controller: currentController)
        MenuBarItemManager.diagLog.info(
            "manual arrangement: wrote \(changed.count) concealed \(section.logString) weight(s) for a Layout edit"
        )
        return queued ? .wroteThenQueued(changed) : .wrote(changed)
    }

    private func prepareConcealedOrderWrite(
        in section: MenuBarSection.Name,
        order: [String]?,
        expectedControllerInstallation: ControllerInstallation?,
        expectedSectionRevision: UInt64?,
        expectedMembers: Set<String>?,
        writeToken: UInt64?,
        requeuesLeft: Int
    ) -> (context: ConcealedWriteTokenContext, plan: ConcealedOrderPlan)? {
        let skip = { (reason: String) -> (ConcealedWriteTokenContext, ConcealedOrderPlan)? in
            SwapLandingReport.noteSkipped(reason, items: SwapWriteScope.arriving)
            return nil
        }
        guard writesConcealedOrderNow, ExplicitLayoutEdit.isActive, section != .visible,
              SpacerOrderProtection.current?.onlyCorrection != true,
              !menuBarAgentIgnoresPreferredPositions,
              let controller = rulesController,
              let installation = rulesControllerInstallation
        else { return skip(String(localized: "the order can’t be written now")) }
        guard OverflowOrderPolicy.isConcealed(section, revealed: controller.revealedSection) else {
            LayoutApplyReport.current?.noteExclusion(.presentationOrRevealHold, scope: .section(section))
            return skip(String(localized: "the section is shown"))
        }
        guard !refuseMenuBarMutationWhileScreenLocked("concealed order write") else {
            return skip(String(localized: "the screen is locked"))
        }
        let plan = deriveConcealedOrderPlan(for: section, explicitOrder: order, on: controller)
        guard plan.desiredOrder.count > 1 else {
            LayoutApplyReport.current?.noteExclusion(.tooFewComparableItems, scope: .section(section))
            return skip(String(localized: "its section has nothing else to order it against"))
        }
        // No writer with no token (ArrivalPlacement, ProfileApply, Organize) and no whole new layout's commit (a swap,
        // profile apply, backup restore, Rebuild or reset) supersedes a queued edit's write, which lands in its turn: a
        // landing may change only its arriving icon's key, so the edit's order would be lost, and a queued write never
        // writes a stale plan (Stage 1, Stage 3; SF-1, B1).
        let context = ConcealedWriteTokenContext(
            section: section,
            controllerInstallation: expectedControllerInstallation ?? installation,
            expectedSectionRevision: expectedSectionRevision ?? controller.sectionEditRevision(for: section),
            enqueuedMembers: expectedMembers ?? plan.members,
            explicitOrder: order,
            writeToken: writeToken,
            requeuesLeft: requeuesLeft
        )
        return (context, plan)
    }

    private func runConcealedOrderWriteInLane(
        context: ConcealedWriteTokenContext,
        store: PermittedPositionStore,
        pairer: ConcealedOrderPairer,
        permit: borrowing StoreWritePermit
    ) async -> ConcealedLaneOutcome {
        // Stage 1, once the lane is held and before the walk. A reveal that began while this waited for the lane draws the
        // section: its own pass orders it then.
        let activePlan: ConcealedOrderPlan
        switch resolveStageOnePlan(context: context) {
        case let .walk(plan): activePlan = plan
        case let .drop(reason, requeue): return ConcealedLaneOutcome(drop: reason, requeue: requeue)
        }
        // Stage 2. Walked once the lane is held, so nothing moves the bar between the walk and the write.
        let orderedItems = activePlan.cached.filter { activePlan.members.contains($0.uniqueIdentifier) }
        guard let list = await pairer(orderedItems, activePlan.cached, store) else {
            let section = context.section
            MenuBarItemManager.diagLog.info("Concealed order of \(section.logString) not written: the menu bar couldn't be read afresh")
            return ConcealedLaneOutcome(drop: .barUnreadable)
        }
        // Stage 3, after the walk: the record is checked again.
        let finalPlan: ConcealedOrderPlan
        var newcomerQueued = false
        switch resolveStageThreePlan(context: context, activePlan: activePlan) {
        case let .write(plan): finalPlan = plan
        case let .writePaired(plan):
            finalPlan = plan
            newcomerQueued = true
        case let .drop(reason, requeue): return ConcealedLaneOutcome(drop: reason, requeue: requeue)
        }
        // Only a writePaired plan can be this short (the others are checked): the queued write orders its member with
        // the newcomer (ruling R).
        guard finalPlan.desiredOrder.count > 1 else { return ConcealedLaneOutcome(newcomerQueued: true) }
        // The last await is behind us: nothing can change the record between this check and the write.
        let changed = list.run { walkedItems in
            SpacerOrderProtection.$current.withValue(SpacerOrderProtection.current?.childForConcealedWrite()) {
                writeConcealedOrder(
                    finalPlan.desiredOrder,
                    members: finalPlan.members,
                    of: context.section,
                    pairing: walkedItems,
                    store: store,
                    permit: permit
                )
            }
        }
        return ConcealedLaneOutcome(changed: changed, newcomerQueued: newcomerQueued)
    }
}
