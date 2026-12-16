//
//  MenuBarItemManager+ConcealedOrderStages.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// A concealed order write's checks after lane admission (Stage 1) and after its walk (Stage 3), and what follows a
/// drop (wringer 02#6, design-r2 §4.1, with the lead's rulings of 12-08).
extension MenuBarItemManager {
    func resolveStageOnePlan(context: ConcealedWriteTokenContext) -> ConcealedStageOnePlan {
        let current: any MenuBarSectionControlling
        switch validateConcealedWriteContext(context) {
        case let .valid(controller): current = controller
        case let .invalid(reason): return .drop(reason, requeue: false)
        }
        let currentRevision = current.sectionEditRevision(for: context.section)
        if let explicitOrder = context.explicitOrder {
            // An explicit order (Organize's) was planned from the record at its read: a newer edit outdates it.
            guard currentRevision == context.expectedSectionRevision else { return .drop(.sectionChanged, requeue: false) }
            let refreshed = deriveConcealedOrderPlan(for: context.section, explicitOrder: explicitOrder, on: current)
            return refreshed.desiredOrder.count > 1 ? .walk(refreshed) : .drop(.tooFewItems, requeue: false)
        }
        let fresh = deriveConcealedOrderPlan(for: context.section, explicitOrder: nil, on: current)
        guard fresh.desiredOrder.count > 1 else { return .drop(.tooFewItems, requeue: false) }
        // A writer with no token writes the record as it is now, whatever moved while it waited (S1).
        if currentRevision == context.expectedSectionRevision || context.writeToken == nil {
            return .walk(fresh)
        }
        // A queued edit whose revision moved re-derives and goes on only when members strictly left (a non-drop move
        // out of Hidden). Equal members at a newer revision (a Hidden -> Visible -> Hidden round trip, a spacer
        // correction) or a newcomer drop this stale plan before itemsToPair. Its token is still the latest, so no newer
        // write is queued: queue one, so the person's edit isn't lost (lead sign-off, 12-08).
        guard fresh.members.isStrictSubset(of: context.enqueuedMembers) else {
            return .drop(.sectionChanged, requeue: true)
        }
        return .walk(fresh)
    }

    func resolveStageThreePlan(
        context: ConcealedWriteTokenContext,
        activePlan: ConcealedOrderPlan
    ) -> ConcealedStageThreePlan {
        let current: any MenuBarSectionControlling
        switch validateConcealedWriteContext(context) {
        case let .valid(controller): current = controller
        case let .invalid(reason): return .drop(reason, requeue: false)
        }
        let currentRevision = current.sectionEditRevision(for: context.section)
        if currentRevision == activePlan.sectionRevision {
            return .write(activePlan)
        }
        if context.explicitOrder != nil {
            return .drop(.sectionChanged, requeue: false)
        }
        let fresh = deriveConcealedOrderPlan(for: context.section, explicitOrder: nil, on: current)
        if fresh.members.isSubset(of: activePlan.members) {
            // The walk paired every member. Equal members at a newer revision (an in-walk reorder or round trip): a queued
            // edit's plan is stale, and validateConcealedWriteContext already dropped it if a newer write was queued, so
            // it queues one fresh write. A writer with no token, or members that only left, write the record now.
            if fresh.members == activePlan.members, context.writeToken != nil {
                return .drop(.sectionChanged, requeue: true)
            }
            return fresh.desiredOrder.count > 1 ? .write(fresh) : .drop(.tooFewItems, requeue: false)
        }
        // A member joined during the walk, which didn't pair it. A queued edit queues one fresh write.
        guard context.writeToken == nil else { return .drop(.sectionChanged, requeue: true) }
        // Ruling R (lead, 12-08; departs from design §4.1 Stage 3's drop): a writer with no token writes the record's
        // order for the members the walk paired, so ArrivalPlacement keeps its arrival, and a write is queued for the
        // newcomer. ConcealedOrderGuard keeps every key outside these members as it was.
        let paired = fresh.desiredOrder.filter(activePlan.members.contains)
        return .writePaired(ConcealedOrderPlan(
            cached: fresh.cached,
            desiredOrder: paired,
            members: Set(paired),
            sectionRevision: fresh.sectionRevision
        ))
    }

    func validateConcealedWriteContext(_ context: ConcealedWriteTokenContext) -> ConcealedWriteValidation {
        guard !Task.isCancelled,
              writesConcealedOrderNow,
              ExplicitLayoutEdit.isActive,
              !menuBarAgentIgnoresPreferredPositions,
              let current = rulesController,
              rulesControllerInstallation == context.controllerInstallation
        else {
            return .invalid(.cannotWriteNow)
        }
        guard isSectionConcealed(context.section, on: current) else { return .invalid(.sectionShown) }
        guard !refuseMenuBarMutationWhileScreenLocked("concealed order write") else { return .invalid(.cannotWriteNow) }
        if let token = context.writeToken, !concealedWriteState.isCurrent(token, for: context.section) {
            return .invalid(.superseded)
        }
        return .valid(current)
    }

    /// A write that dropped after its plan: the reason goes to the apply under way (a-S5) and a landing, and a stale
    /// queued edit queues a fresh write within the cap.
    func finishDroppedConcealedWrite(
        _ drop: ConcealedWriteDrop,
        requeue: Bool,
        context: ConcealedWriteTokenContext
    ) -> ConcealedWriteResult {
        let section = context.section
        switch drop {
        case .sectionShown:
            LayoutApplyReport.current?.noteExclusion(.presentationOrRevealHold, scope: .section(section))
            SwapLandingReport.noteSkipped(String(localized: "the section is shown"), items: SwapWriteScope.arriving)
        case .tooFewItems:
            LayoutApplyReport.current?.noteExclusion(.tooFewComparableItems, scope: .section(section))
            SwapLandingReport.noteSkipped(String(localized: "its section has nothing else to order it against"), items: SwapWriteScope.arriving)
        default:
            LayoutApplyReport.current?.noteDroppedConcealedWrite(section, drop)
            SwapLandingReport.noteSkipped(String(localized: "the order couldn’t be written"), items: SwapWriteScope.arriving)
        }
        guard requeue else { return .dropped(drop) }
        guard context.requeuesLeft > 0 else {
            MenuBarItemManager.diagLog.debug("Concealed order write not queued again: its edit was queued again three times already")
            return .dropped(.requeueCapReached)
        }
        requeueConcealedWrite(context)
        return .dropped(drop)
    }

    /// Queues a fresh write of the section's record, as a stale edit's (within the cap, which the caller checks) or a
    /// newcomer's (ruling R). Whether the entry point queued it: its gates may refuse (N7).
    @discardableResult
    func requeueConcealedWrite(_ context: ConcealedWriteTokenContext) -> Bool {
        #if DEBUG
        if let hook = Self.concealedWriteRequeueForTesting {
            hook(context.section)
            return true
        }
        #endif
        // A Layout edit's write of the current record, as the edit it re-queues was, and part of no apply (N2): never
        // under the landing whose write queued it for a newcomer (ruling R), which allows only the arriving icon's key
        // and would refuse the newcomer's, nor under the apply that queued it, whose report, moved items, Apple scope and
        // spacer protection were that apply's.
        return SwapWriteScope.outside {
            SwapLandingReport.$current.withValue(nil) {
                LayoutApplyReport.$current.withValue(nil) {
                    EditScope.$moved.withValue([]) {
                        ProfileOrderScope.$apple.withValue(nil) {
                            SpacerOrderProtection.$current.withValue(nil) {
                                writeConcealedOrderForManualEdit(in: context.section, requeuesLeft: context.requeuesLeft - 1)
                            }
                        }
                    }
                }
            }
        }
    }

    func isSectionConcealed(
        _ section: MenuBarSection.Name,
        on controller: any MenuBarSectionControlling
    ) -> Bool {
        let revealed = controller.revealedSection
        return revealed != section && !(section == .hidden && revealed == .alwaysHidden)
    }

    func deriveConcealedOrderPlan(
        for section: MenuBarSection.Name,
        explicitOrder: [String]?,
        on controller: any MenuBarSectionControlling
    ) -> ConcealedOrderPlan {
        let cached = Self.concealedOrderPairing(itemCache.managedItems)
        // A withdrawn spacer has no physical key to write. Its recorded slot is restored on reveal.
        let cachedIdentifiers = concealedOrderIdentifiers(cached, spacerIDs: MenuBarSpacerIdentity.storedIDs())
        let desiredOrder = (explicitOrder ?? controller.sectionItemOrder[section] ?? [])
            .filter { controller.section(for: $0) == section && cachedIdentifiers.contains($0) }
        return ConcealedOrderPlan(
            cached: cached,
            desiredOrder: desiredOrder,
            members: Set(desiredOrder),
            sectionRevision: controller.sectionEditRevision(for: section)
        )
    }
}
