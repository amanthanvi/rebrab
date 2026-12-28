//
//  MenuBarItemManager+RevealClickDispatch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Cocoa
@preconcurrency import CoreGraphics
import MenuBarModel

extension MenuBarItemManager {
    /// Outcome of a single `revealInPlaceAndClick` or `revealAndPress` attempt, keeping
    /// terminal refusals distinct from an ordinary non-opening attempt.
    enum RevealClickAttemptOutcome: Equatable {
        case opened(ConcealedItemOpenMethod)
        /// The app took the press or click and showed nothing. It may have acted, so nothing may follow.
        case deliveredUnseen(ConcealedItemOpenMethod)
        case submittedUnacknowledged
        case notOpened
        case refused(PressRefusalReason)

        /// An item can mute sound or run a program without opening a window, and a slow menu can open after Rebrab stops
        /// looking. Never repeat a delivered press or click just to see a menu, or report that a window was observed.
        static func delivered(
            via method: ConcealedItemOpenMethod,
            reacted: Bool,
            modifiers: ItemClickModifiers = []
        ) -> Self {
            ClickAttemptPolicy.revealedClickOpened(didReact: reacted, modifiers: modifiers) ? .opened(method) : .deliveredUnseen(method)
        }
    }

    func runSyntheticClickAttempts(
        item: MenuBarItem,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        attemptBudget: Int,
        priorSiblings: SiblingIdentityContext? = nil,
        authorization: PressAuthorization
    ) async throws -> ClickReactionVerifier.Reaction {
        let attemptStartTime = ContinuousClock.now
        for attempt in 1 ... attemptBudget {
            guard !Task.isCancelled else { throw EventError.cannotComplete }
            guard authorization.isStillAuthorized else { throw EventError.authorizationRevoked }
            do {
                return try await performOneSyntheticAttempt(
                    attempt: attempt,
                    item: item,
                    mouseButton: mouseButton,
                    modifiers: modifiers,
                    priorSiblings: priorSiblings,
                    authorization: authorization
                )
            } catch {
                let attemptDuration = attemptStartTime.duration(to: .now)
                MenuBarItemManager.diagLog.debug("Attempt \(Int(attempt)) failed after \(Int(attemptDuration.milliseconds))ms: \(DiagnosticLogger.errorCode(error))")
                let next = ClickAttemptPolicy.afterFailure(
                    attempt: attempt,
                    budget: attemptBudget,
                    failure: (error as? EventError)?.attemptFailure ?? .other
                )
                guard !next.retries else {
                    await eventSleep()
                    continue
                }
                if next.recordsUnresponsiveOwner {
                    failureLedger.recordFailure(for: item, kind: .unresponsiveOwner)
                }
                throw next.reportsCannotComplete ? EventError.cannotComplete : error
            }
        }
        throw EventError.cannotComplete
    }

    private func performOneSyntheticAttempt(
        attempt: Int,
        item: MenuBarItem,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        priorSiblings: SiblingIdentityContext?,
        authorization: PressAuthorization
    ) async throws -> ClickReactionVerifier.Reaction {
        let clickStartTime = ContinuousClock.now
        let snapshot = ClickReactionVerifier.snapshot(for: item)
        try await postClickEvents(
            item: item,
            mouseButton: mouseButton,
            modifiers: modifiers,
            authorization: authorization,
            priorSiblings: priorSiblings
        )
        let clickDuration = clickStartTime.duration(to: .now)
        MenuBarItemManager.diagLog.debug("Attempt \(Int(attempt)) succeeded in \(Int(clickDuration.milliseconds))ms, finished with click")
        let reaction = await ClickReactionVerifier.verifyAllowingLateOpen(against: snapshot)
        if reaction.didReact {
            failureLedger.recordSuccess(for: item)
        } else {
            MenuBarItemManager.diagLog.debug("The item acknowledged the click but was not seen reacting to it")
        }
        return reaction
    }

    func revealInPlaceAndClick(
        item: MenuBarItem,
        with mouseButton: CGMouseButton,
        on displayID: CGDirectDisplayID?,
        trying methods: [ConcealedItemOpenMethod],
        controller: any MenuBarSectionControlling,
        modifiers: ItemClickModifiers = [],
        authorization: PressAuthorization,
        allowsPlacement: Bool,
        mintedItemGrantID: UInt64? = nil,
        priorSiblings: SiblingIdentityContext? = nil,
        revealToken: inout UInt64?
    ) async -> RevealClickAttemptOutcome {
        if let reason = authorization.refusalReason() { return .refused(reason) }
        let preRevealSiblings = siblingIdentityContext(for: item, merging: priorSiblings)
        await ensureOwnedRevealSettled(
            for: item.uniqueIdentifier,
            controller: controller,
            grantID: mintedItemGrantID,
            placement: allowsPlacement ? (item, authorization) : nil,
            revealToken: &revealToken
        )
        if let reason = authorization.refusalReason() { return .refused(reason) }
        // A click on an item macOS hasn't drawn yet finds no seat, or can't tell it from the app's other items.
        _ = await waitUntilDrawn(item)
        if let reason = authorization.refusalReason() { return .refused(reason) }

        let initialContext = siblingIdentityContext(for: item, merging: preRevealSiblings)
        let targetResult = await resolveRevealPressTarget(for: item, methods: methods, context: initialContext)
        guard case let .resolved(pressTarget, context) = targetResult else {
            if case let .refused(reason) = targetResult { return .refused(reason) }
            return .notOpened
        }
        if let reason = authorization.refusalReason() { return .refused(reason) }

        let directResult = await attemptRevealDirectPress(
            pressTarget: pressTarget,
            mouseButton: mouseButton,
            modifiers: modifiers,
            methods: methods,
            context: context,
            authorization: authorization
        )
        let finalResult: RevealClickAttemptOutcome = switch directResult {
        case .opened, .deliveredUnseen, .submittedUnacknowledged, .refused:
            directResult
        case .notOpened:
            await attemptRevealSyntheticClick(
                item: pressTarget ?? item,
                mouseButton: mouseButton,
                displayID: displayID,
                modifiers: modifiers,
                methods: methods,
                priorSiblings: context,
                authorization: authorization
            )
        }
        return await finishRevealClickOutcome(
            finalResult,
            item: item,
            controller: controller,
            revealToken: revealToken
        )
    }

    /// An in-place fallback or a withdrawn Apple item may already own a reveal.
    /// Every successful dispatch retires that exact reveal when its menu closes.
    func finishRevealClickOutcome(
        _ outcome: RevealClickAttemptOutcome,
        item: MenuBarItem,
        controller: any MenuBarSectionControlling,
        revealToken: UInt64?
    ) async -> RevealClickAttemptOutcome {
        switch outcome {
        case .opened, .deliveredUnseen, .submittedUnacknowledged:
            guard let token = revealToken else { return outcome }
            await eventSleep(for: Constants.MenuBarTuning.thawBarPostClickSettle)
            controller.scheduleTemporaryItemConceal(item.uniqueIdentifier, token: token)
            return outcome
        case .notOpened, .refused:
            return outcome
        }
    }

    private enum RevealTargetResolution {
        case resolved(MenuBarItem?, SiblingIdentityContext)
        case refused(PressRefusalReason)
    }

    func ensureOwnedRevealSettled(
        for identifier: String,
        controller: any MenuBarSectionControlling,
        grantID: UInt64? = nil,
        placement: (item: MenuBarItem, authorization: PressAuthorization)? = nil,
        revealToken: inout UInt64?
    ) async {
        guard revealToken == nil else { return }
        revealToken = controller.beginTemporaryItemReveal(identifier, grantID: grantID)
        if let placement, let revealToken, let controller = controller as? RebrabSectionController {
            await placeTemporaryItem(placement.item, controller: controller, token: revealToken, authorization: placement.authorization)
        }
        controller.refresh(forceRestrictionPulse: false, forceReapply: true)
        await (controller as? any HidingApplying)?.applyNow()
        await eventSleep(for: Constants.MenuBarTuning.thawBarRevealSettle)
    }

    /// Waits for macOS to draw a revealed item where a press or click can reach it, and returns whether it did in time.
    func waitUntilDrawn(_ item: MenuBarItem) async -> Bool {
        let pid = resolvedPID(for: item)
        #if DEBUG
        if let override = ConcealedPress.waitForDrawn { return await override(pid) }
        #endif
        return await MenuBarAXQueries.waitForDrawnStatusItem(pid: pid, timeout: Constants.MenuBarTuning.thawBarRevealAXWait)
    }

    private func resolveRevealPressTarget(
        for item: MenuBarItem,
        methods: [ConcealedItemOpenMethod],
        context: SiblingIdentityContext
    ) async -> RevealTargetResolution {
        guard methods.contains(.revealAndPress), let fresh = await ClickBoundsRead.ownApp(of: item) else {
            return .resolved(nil, context)
        }
        let freshSameOwner = PositiveItemIdentity.sameOwnerFreshItems(for: item, among: fresh)
        let observedSiblings = context.hasKnownSiblings || freshSameOwner.count > 1
        let observedDuplicate = context.hasDuplicateSiblingTitle
            || freshSameOwner.count { $0.tag.canonicalTitle == item.tag.canonicalTitle } > 1
        let merged = SiblingIdentityContext(
            hasKnownSiblings: observedSiblings,
            hasDuplicateSiblingTitle: observedDuplicate,
            retainedSnapshots: context.retainedSnapshots,
            lastRead: context.lastRead
        )
        if let target = ClickBoundsRead.pressTarget(
            for: item,
            among: fresh,
            hasKnownSiblings: observedSiblings,
            hasDuplicateSiblingTitle: observedDuplicate
        ) {
            return .resolved(target, merged)
        }
        return fresh.isEmpty ? .resolved(nil, merged) : .refused(.identityUnverified)
    }

    private func attemptRevealDirectPress(
        pressTarget: MenuBarItem?,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        methods: [ConcealedItemOpenMethod],
        context: SiblingIdentityContext,
        authorization: PressAuthorization
    ) async -> RevealClickAttemptOutcome {
        guard methods.contains(.revealAndPress),
              ClickAttemptPolicy.mayPress(modifiers: modifiers),
              mouseButton == .left,
              let pressTarget
        else {
            return .notOpened
        }
        let direct = await MenuBarItemDirectPresser.press(
            item: pressTarget,
            hasKnownSiblings: context.hasKnownSiblings,
            hasDuplicateSiblingTitle: context.hasDuplicateSiblingTitle,
            authorization: authorization
        )
        switch direct {
        case let .opened(reaction) where reaction.didReact:
            MenuBarItemManager.diagLog.debug("Opened the item without synthesizing events")
            failureLedger.recordSuccess(for: pressTarget)
            return .opened(.revealAndPress)
        case .opened, .unseen:
            return .delivered(via: .revealAndPress, reacted: false)
        case let .refused(reason):
            return .refused(reason)
        case .notOpened:
            return .notOpened
        }
    }

    private func attemptRevealSyntheticClick(
        item: MenuBarItem,
        mouseButton: CGMouseButton,
        displayID: CGDirectDisplayID?,
        modifiers: ItemClickModifiers,
        methods: [ConcealedItemOpenMethod],
        priorSiblings: SiblingIdentityContext,
        authorization: PressAuthorization
    ) async -> RevealClickAttemptOutcome {
        guard methods.contains(.revealAndClick) else { return .notOpened }
        if let reason = authorization.refusalReason() { return .refused(reason) }
        if displayID != nil { barSettling.note(.thawPressFlipsDisplay) }
        do {
            let clicked = try await ClickAim.$barDisplay.withValue(displayID) {
                try await click(
                    item: item,
                    with: mouseButton,
                    order: .clickOnly,
                    modifiers: modifiers,
                    priorSiblings: priorSiblings,
                    authorization: authorization
                )
            }
            return .delivered(via: .revealAndClick, reacted: clicked.reaction.didReact, modifiers: modifiers)
        } catch EventError.clickSubmittedAcknowledgmentLost {
            MenuBarItemManager.diagLog.warning(
                "revealInPlaceAndClick: click submitted without acknowledgment; stopping plan"
            )
            return .submittedUnacknowledged
        } catch EventError.identityUnverified {
            return .refused(.identityUnverified)
        } catch EventError.authorizationRevoked {
            return .refused(authorization.refusalReason() ?? .authorizationRevoked)
        } catch {
            MenuBarItemManager.diagLog.error("revealInPlaceAndClick: click failed: \(DiagnosticLogger.errorCode(error))")
            return .notOpened
        }
    }
}
