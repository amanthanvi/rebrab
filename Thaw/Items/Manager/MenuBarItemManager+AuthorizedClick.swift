//
//  MenuBarItemManager+AuthorizedClick.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Cocoa
@preconcurrency import CoreGraphics
import MenuBarControlCore
import MenuBarModel

extension MenuBarItemManager {
    /// Sibling and bar-read context for positive item-identity verification.
    struct SiblingIdentityContext: Sendable {
        let hasKnownSiblings: Bool
        let hasDuplicateSiblingTitle: Bool
        let retainedSnapshots: [MenuBarItem]
        let lastRead: MenuBarSnapshot?
    }

    /// Live sibling context for `item`, counting only live cache items and retained snapshots, as the
    /// controller publishes them, naming the app's current process (never stale 30-day record keys).
    func siblingIdentityContext(
        for item: MenuBarItem,
        merging prior: SiblingIdentityContext? = nil
    ) -> SiblingIdentityContext {
        let retained = (rulesController as? RebrabSectionController)?.publishedRetainedSnapshots ?? []
        let lastRead = NativeOverflowSignals.lastRead()
        let hasSiblings = PositiveItemIdentity.hasKnownSiblings(
            for: item, liveItems: managedItems, retainedSnapshots: retained, pid: resolvedPID, lastRead: lastRead
        ) || (prior?.hasKnownSiblings ?? false)
        let hasDuplicate = PositiveItemIdentity.hasDuplicateSiblingTitle(
            for: item, liveItems: managedItems, retainedSnapshots: retained, pid: resolvedPID
        ) || (prior?.hasDuplicateSiblingTitle ?? false)
        return SiblingIdentityContext(
            hasKnownSiblings: hasSiblings,
            hasDuplicateSiblingTitle: hasDuplicate,
            retainedSnapshots: retained,
            lastRead: lastRead
        )
    }

    func axStatusItemMatch(for item: MenuBarItem, priorSiblings: SiblingIdentityContext? = nil) -> AXStatusItemMatch {
        let context = siblingIdentityContext(for: item, merging: priorSiblings)
        return AXStatusItemMatch(
            item: item,
            hasKnownSiblings: context.hasKnownSiblings,
            hasDuplicateSiblingTitle: context.hasDuplicateSiblingTitle
        )
    }

    /// Surfaces a privacy-safe visible refusal reason when positive identity fails,
    /// triggers a cache refresh, and for interactive concealed clicks leaves the item
    /// briefly shown on the bar if authorization is still valid.
    func handleIdentityUnverified(
        for item: MenuBarItem,
        isConcealed: Bool,
        authorization: PressAuthorization,
        mintedItemGrantID: UInt64? = nil,
        controller: any MenuBarSectionControlling,
        revealToken: inout UInt64?,
        keptManualReveal: inout Bool,
        trigger: ItemActivationTrigger
    ) -> MenuBarItemActivationOutcome {
        MenuBarItemManager.diagLog.notice(
            "clickConcealedItem: refused the item (no positive identity)"
        )
        #if DEBUG
        ConcealedPress.refused?("identityUnverified")
        #endif
        scheduleCoalescedCacheRerun()
        guard trigger == .interactive else {
            return .identityUnverified
        }
        let message: LocalizedStringResource
        if isConcealed, authorization.isStillAuthorized {
            let token = revealToken ?? controller.beginTemporaryItemReveal(
                item.uniqueIdentifier,
                grantID: mintedItemGrantID
            )
            revealToken = token
            controller.scheduleTemporaryItemConceal(item.uniqueIdentifier, token: token)
            keptManualReveal = true
            message = "Couldn’t verify which icon to open; shown in the menu bar briefly"
        } else {
            message = "Couldn’t verify which icon to open; try again in a moment"
        }
        #if DEBUG
        if let noticeHook = ConcealedPress.identityNotice {
            noticeHook(String(localized: message))
            return .identityUnverified
        }
        #endif
        RebrabHUD.show(symbol: "exclamationmark.triangle", text: message, displayDuration: .seconds(4))
        return .identityUnverified
    }

    private func handleVisibleIdentityUnverified(
        for item: MenuBarItem,
        authorization: PressAuthorization,
        controller: any MenuBarSectionControlling,
        trigger: ItemActivationTrigger
    ) -> MenuBarItemActivationOutcome {
        var noReveal: UInt64?
        var kept = false
        return handleIdentityUnverified(
            for: item,
            isConcealed: false,
            authorization: authorization,
            controller: controller,
            revealToken: &noReveal,
            keptManualReveal: &kept,
            trigger: trigger
        )
    }

    /// Clicks an already-visible, drawn, non-folded item at its frame, stopping immediately
    /// on terminal refusal or uncertain dispatch without falling through to a synthetic click.
    func clickVisibleItemAtFrame(
        _ item: MenuBarItem,
        with mouseButton: CGMouseButton,
        on otherDisplay: CGDirectDisplayID? = nil,
        modifiers: ItemClickModifiers,
        authorization: PressAuthorization,
        controller: any MenuBarSectionControlling,
        priorSiblings: SiblingIdentityContext? = nil,
        trigger: ItemActivationTrigger
    ) async -> MenuBarItemActivationOutcome {
        guard authorization.isStillAuthorized else { return .activationFailed }
        // An accessibility press opens on the active display. A different bar needs a
        // real click at the mirrored seat, with the usual positive identity checks.
        if otherDisplay == nil, mouseButton == .left, ClickAttemptPolicy.mayPress(modifiers: modifiers), isElectronItem(item) {
            let pressOutcome = await pressItemViaAccessibilityOutcome(item, authorization: authorization, priorSiblings: priorSiblings)
            switch pressOutcome {
            case .delivered:
                MenuBarItemManager.diagLog.info("clickConcealedItem: opened a visible item via AX press")
                return .completed(reactionObserved: false)
            case .refused(.identityUnverified):
                return handleVisibleIdentityUnverified(
                    for: item,
                    authorization: authorization,
                    controller: controller,
                    trigger: trigger
                )
            case .refused, .uncertain:
                return .activationFailed
            case .notDispatched:
                guard authorization.isStillAuthorized else { return .activationFailed }
            }
        }
        do {
            if otherDisplay != nil { barSettling.note(.thawPressFlipsDisplay) }
            let reaction = try await ClickAim.$barDisplay.withValue(otherDisplay) {
                try await click(
                    item: item,
                    with: mouseButton,
                    pressFirst: otherDisplay == nil,
                    modifiers: modifiers,
                    priorSiblings: priorSiblings,
                    authorization: authorization
                )
            }
            return .completed(reactionObserved: reaction.didReact)
        } catch EventError.identityUnverified {
            return handleVisibleIdentityUnverified(
                for: item,
                authorization: authorization,
                controller: controller,
                trigger: trigger
            )
        } catch {
            return .activationFailed
        }
    }

    /// Closes an item's already-open menu once; returns `.activationFailed` or `.identityUnverified`
    /// if the close press was refused or not dispatched, while preserving `.completed(reactionObserved: false)`
    /// for a delivered press whose closed window produces no new-window reaction.
    func closeOpenMenuIfNeeded(
        item: MenuBarItem,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        wasOwnerless: Bool,
        menusBefore: Set<CGWindowID>,
        authorization: PressAuthorization,
        mintedItemGrantID: UInt64? = nil,
        controller: any MenuBarSectionControlling,
        priorSiblings: SiblingIdentityContext? = nil,
        revealToken: inout UInt64?,
        keptManualReveal: inout Bool,
        trigger: ItemActivationTrigger
    ) async -> MenuBarItemActivationOutcome? {
        let key = item.canonicalIdentifier
        guard mouseButton == .left,
              ClickAttemptPolicy.mayPress(modifiers: modifiers),
              let opened = menusOpenedByClick[key],
              !opened.isDisjoint(with: menusBefore)
        else {
            return nil
        }
        menusOpenedByClick[key] = nil
        let dispatch = await pressConcealedItemExactlyOutcome(
            item,
            wasOwnerless: wasOwnerless,
            authorization: authorization,
            priorSiblings: priorSiblings
        )
        switch dispatch {
        case let .delivered(reacted):
            MenuBarItemManager.diagLog.info(
                "clickConcealedItem: the item had its menu open; pressed once to close it"
            )
            return .completed(reactionObserved: reacted)
        case .refused(.identityUnverified):
            menusOpenedByClick[key] = opened
            return handleIdentityUnverified(
                for: item,
                isConcealed: true,
                authorization: authorization,
                mintedItemGrantID: mintedItemGrantID,
                controller: controller,
                revealToken: &revealToken,
                keptManualReveal: &keptManualReveal,
                trigger: trigger
            )
        case .refused, .notDispatched, .uncertain:
            menusOpenedByClick[key] = opened
            return .activationFailed
        }
    }

    /// Authorization- and identity-gated own-app AX press via the bounded in-process executor.
    func pressItemViaAccessibilityOutcome(
        _ item: MenuBarItem,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext? = nil
    ) async -> PressDispatchOutcome {
        if let reason = authorization.refusalReason() {
            return .refused(reason)
        }
        let match = axStatusItemMatch(for: item, priorSiblings: priorSiblings)
        return await MenuBarAXQueries.pressStatusItem(
            pid: resolvedPID(for: item),
            match: match,
            authorization: authorization
        )
    }

    /// Direct AX hit-test press rung used by `click(...)`, stopping immediately on terminal
    /// refusal before `hidEventManager.stopAll()` or synthetic click attempts run.
    func runDirectPressRung(
        item: MenuBarItem,
        pressFirst: Bool,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        requireObservedReaction: Bool,
        priorSiblings: SiblingIdentityContext? = nil,
        authorization: PressAuthorization
    ) async throws -> ClickReactionVerifier.Reaction? {
        guard ClickAttemptPolicy.pressesFirst(pressFirst, button: mouseButton, modifiers: modifiers) else {
            return nil
        }
        if let reason = authorization.refusalReason() {
            throw reason == .identityUnverified ? EventError.identityUnverified(item) : EventError.authorizationRevoked
        }
        let context = siblingIdentityContext(for: item, merging: priorSiblings)
        let direct = await MenuBarItemDirectPresser.press(
            item: item,
            hasKnownSiblings: context.hasKnownSiblings,
            hasDuplicateSiblingTitle: context.hasDuplicateSiblingTitle,
            authorization: authorization
        )
        switch direct {
        case let .opened(reaction):
            let outcome = ClickAttemptPolicy.pressOutcome(
                didReact: reaction.didReact,
                requireObservedReaction: requireObservedReaction
            )
            if outcome != .postRealClick {
                MenuBarItemManager.diagLog.debug("Pressed the item without synthesizing events: \(outcome == .opened ? "opened" : "accepted without a reaction")")
                if outcome == .opened {
                    failureLedger.recordSuccess(for: item)
                }
                return reaction
            }
            MenuBarItemManager.diagLog.debug(
                "The item took the press but was not seen reacting; posting a real click"
            )
            return nil
        case .refused(.identityUnverified):
            throw EventError.identityUnverified(item)
        case .refused:
            throw EventError.authorizationRevoked
        case .notOpened:
            return nil
        }
    }

    /// Resolves `authorization` for `clickConcealedItem`, verifying pre-preflight generations
    /// and deputy validity survived `refusesFoldedClick` before raising any prompt.
    func resolvePressAuthorization(
        for item: MenuBarItem,
        isConcealed: Bool,
        gate: RevealGate,
        providedAuthorization: PressAuthorization?,
        providedMintedGrantID: UInt64?,
        prePreflightGeneration: Int,
        prePreflightZen: Int,
        deputy: DeputyAdmission?,
        trigger: ItemActivationTrigger
    ) async -> (authorization: PressAuthorization, mintedItemGrantID: UInt64?)? {
        if let providedAuthorization {
            guard providedAuthorization.isStillAuthorized else { return nil }
            return (providedAuthorization, providedMintedGrantID)
        }
        guard gate.securityGeneration == prePreflightGeneration,
              gate.zenStarts == prePreflightZen,
              deputy?.isStillValid() != false
        else {
            return nil
        }
        return await gate.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: isConcealed,
            deputy: deputy,
            trigger: trigger
        )
    }

    func resolveAimedClickBounds(
        for item: MenuBarItem,
        fresh: ClickBoundsRead.FreshBoundsMatch,
        hasSiblings: Bool,
        hasDuplicate: Bool
    ) async throws -> CGRect {
        let displays = ClickBoundsRead.displays()
        if let rejection = ClickTargetCheck.rejection(
            for: fresh.bounds,
            barWidth: ClickTargetCheck.barWidth(for: fresh.bounds, displays: displays),
            displays: displays
        ) {
            MenuBarItemManager.diagLog.warning("postClickEvents: the item's frame is \(rejection.logToken); not clicking")
            throw EventError.missingItemBounds(item)
        }
        let drawnBar = await ClickBoundsRead.drawnBar()
        guard let aimedBounds = DrawnItemFrame.clickFrame(
            for: fresh.bounds,
            ownerPID: item.ownerPID,
            sourcePID: item.sourcePID,
            in: drawnBar,
            displays: displays,
            hasKnownSiblings: hasSiblings,
            hasDuplicateSiblingTitle: hasDuplicate,
            siblingAXFrames: fresh.siblingAXFrames
        ) else {
            MenuBarItemManager.diagLog.warning("postClickEvents: the item's frame has no verified drawn seat; not clicking")
            throw (hasSiblings || hasDuplicate) ? EventError.identityUnverified(item) : EventError.missingItemBounds(item)
        }
        return aimedBounds
    }

    /// Builds the synchronous `nonisolated @Sendable` identity verifier used inside `makeEntryEventTap`
    /// right before posting synthetic mouse-down (R1: per-element reads under ONE 50 ms deadline,
    /// zero system-wide hit-tests, checking PID, X+Y frame, confirmed container, and `CFEqual` membership).
    static nonisolated func makeSyncIdentityVerifier(
        item: MenuBarItem,
        aim: VerifiedClickAim
    ) -> @Sendable () -> Bool {
        {
            MenuBarItemDirectPresser.verifyContainerSynchronously(
                aim.verifiedElement,
                at: aim.hitTestPoint,
                for: item,
                match: aim.match
            )
        }
    }
}
