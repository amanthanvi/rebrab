//
//  MenuBarItemManager+ConcealedDispatch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Cocoa
@preconcurrency import CoreGraphics
import MenuBarModel

extension MenuBarItemManager {
    private struct ConcealedOpenContext {
        let item: MenuBarItem
        let identity: OpenMethodIdentity
        let mouseButton: CGMouseButton
        let otherDisplay: CGDirectDisplayID?
        let foldedOrigin: Bool
        let modifiers: ItemClickModifiers
        let wasOwnerless: Bool
        let menusBefore: Set<CGWindowID>
        let authorization: PressAuthorization
        let mintedItemGrantID: UInt64?
        let controller: any MenuBarSectionControlling
        let priorSiblings: SiblingIdentityContext?
        let trigger: ItemActivationTrigger
        /// The method the click starts with, once planned.
        var planned: ConcealedItemOpenMethod?
    }

    func runConcealedOpenAttempts(
        item: MenuBarItem,
        mouseButton: CGMouseButton,
        displayID: CGDirectDisplayID,
        foldedOrigin: Bool,
        modifiers: ItemClickModifiers,
        wasOwnerless: Bool,
        menusBefore: Set<CGWindowID>,
        authorization: PressAuthorization,
        mintedItemGrantID: UInt64? = nil,
        controller: any MenuBarSectionControlling,
        priorSiblings: SiblingIdentityContext,
        revealToken: inout UInt64?,
        keptManualReveal: inout Bool,
        trigger: ItemActivationTrigger
    ) async -> MenuBarItemActivationOutcome {
        if requiresOverflowOpening(item, foldedOrigin: foldedOrigin, on: displayID) {
            return await openFoldedItem(
                item,
                on: displayID,
                mouseButton: mouseButton,
                modifiers: modifiers,
                authorization: authorization,
                priorSiblings: priorSiblings,
                mintedItemGrantID: mintedItemGrantID,
                revealToken: &revealToken,
                trigger: trigger
            )
        }
        let context = ConcealedOpenContext(
            item: item,
            identity: openMethodIdentity(for: item),
            mouseButton: mouseButton,
            otherDisplay: displayID != Self.currentActiveMenuBarDisplayID ? displayID : nil,
            foldedOrigin: foldedOrigin,
            modifiers: modifiers,
            wasOwnerless: wasOwnerless,
            menusBefore: menusBefore,
            authorization: authorization,
            mintedItemGrantID: mintedItemGrantID,
            controller: controller,
            priorSiblings: priorSiblings,
            trigger: trigger
        )
        return await runPlannedAttempts(for: context, revealToken: &revealToken, keptManualReveal: &keptManualReveal)
    }

    private func runPlannedAttempts(
        for context: ConcealedOpenContext,
        revealToken: inout UInt64?,
        keptManualReveal: inout Bool
    ) async -> MenuBarItemActivationOutcome {
        let inPlace: [[ConcealedItemOpenMethod]] = [[.pressInPlace], [.showMenuInPlace]]
        var clickWasRefused = false
        let attempts = await plannedConcealedOpenAttempts(for: context)
        var context = context
        context.planned = attempts.first?.first
        for attempt in attempts {
            guard context.authorization.isStillAuthorized, !Task.isCancelled else { return .activationFailed }
            let result = await runSingleConcealedAttempt(attempt: attempt, context: context, revealToken: &revealToken)
            // The revealed item had no seat that could be told from the app's other items, and nothing was sent. The method
            // in place finds it by its label in the app's own bar, and refuses on its own when that isn't unique.
            if result == .refused(.identityUnverified), !inPlace.contains(attempt), let last = attempts.last, inPlace.contains(last),
               context.otherDisplay == nil
            {
                clickWasRefused = true
                continue
            }
            if let outcome = finishConcealedAttempt(
                result: result,
                attempt: attempt,
                context: context,
                revealToken: &revealToken,
                keptManualReveal: &keptManualReveal
            ) {
                return outcome
            }
        }
        if clickWasRefused, let outcome = finishConcealedAttempt(
            result: .refused(.identityUnverified),
            attempt: [.revealAndClick],
            context: context,
            revealToken: &revealToken,
            keptManualReveal: &keptManualReveal
        ) {
            return outcome
        }
        return finishExhaustedConcealedAttempts(context: context, revealToken: &revealToken, keptManualReveal: &keptManualReveal)
    }

    private func plannedConcealedOpenAttempts(for context: ConcealedOpenContext) async -> [[ConcealedItemOpenMethod]] {
        let learned = await plannedOpenMethod(
            for: context.item,
            button: context.mouseButton,
            modifiers: context.modifiers,
            onAnotherDisplay: context.otherDisplay != nil
        )
        let needsRealRightClick = context.mouseButton == .right && learned == .revealAndClick
        let showInMenuBar = needsRealRightClick || appState?.settings.thawBar.openHiddenItemsInMenuBar ?? false
        return ConcealedItemOpenMethod.openAttempts(
            for: context.mouseButton,
            learned: learned,
            showInMenuBar: showInMenuBar,
            onAnotherDisplay: context.otherDisplay != nil,
            folded: isFoldedTile(context.item, foldedOrigin: context.foldedOrigin),
            modifiers: context.modifiers
        )
    }

    private func runSingleConcealedAttempt(
        attempt: [ConcealedItemOpenMethod],
        context: ConcealedOpenContext,
        revealToken: inout UInt64?
    ) async -> RevealClickAttemptOutcome {
        switch attempt[0] {
        case .pressInPlace, .showMenuInPlace:
            await revealAndPressConcealedItemOutcome(
                context.item,
                method: attempt[0],
                controller: context.controller,
                wasOwnerless: context.wasOwnerless,
                authorization: context.authorization,
                mintedItemGrantID: context.mintedItemGrantID,
                priorSiblings: context.priorSiblings,
                revealToken: &revealToken
            )
        case .revealAndPress, .revealAndClick:
            await revealInPlaceAndClick(
                item: context.item,
                with: context.mouseButton,
                on: context.otherDisplay,
                trying: attempt,
                controller: context.controller,
                modifiers: context.modifiers,
                authorization: context.authorization,
                allowsPlacement: context.trigger == .interactive && !context.wasOwnerless,
                mintedItemGrantID: context.mintedItemGrantID,
                priorSiblings: context.priorSiblings,
                revealToken: &revealToken
            )
        }
    }

    private func finishConcealedAttempt(
        result: RevealClickAttemptOutcome,
        attempt: [ConcealedItemOpenMethod],
        context: ConcealedOpenContext,
        revealToken: inout UInt64?,
        keptManualReveal: inout Bool
    ) -> MenuBarItemActivationOutcome? {
        switch result {
        case let .opened(opened):
            let key = context.item.canonicalIdentifier
            MenuBarItemManager.diagLog.info("clickConcealedItem: opened the item via \(opened.logToken)")
            menusOpenedByClick[key] = ownerMenuWindowIDs(context.item).subtracting(context.menusBefore)
            remember(opened, seen: true, in: context)
            return .completed(reactionObserved: context.modifiers.isEmpty || menusOpenedByClick[key]?.isEmpty == false)
        case .submittedUnacknowledged:
            MenuBarItemManager.diagLog.warning(
                "clickConcealedItem: an attempt of \(attempt.count) method(s) submitted without acknowledgment; ending open plan"
            )
            remember(.revealAndClick, seen: false, in: context)
            return .completed(reactionObserved: false)
        case let .deliveredUnseen(method):
            MenuBarItemManager.diagLog.info("clickConcealedItem: the item took \(method.logToken) and showed nothing")
            remember(method, seen: false, in: context)
            return .completed(reactionObserved: false)
        case .refused(.identityUnverified):
            return handleIdentityUnverified(
                for: context.item,
                isConcealed: true,
                authorization: context.authorization,
                mintedItemGrantID: context.mintedItemGrantID,
                controller: context.controller,
                revealToken: &revealToken,
                keptManualReveal: &keptManualReveal,
                trigger: context.trigger
            )
        case .refused:
            return .activationFailed
        case .notOpened:
            MenuBarItemManager.diagLog.debug(
                "clickConcealedItem: an attempt of \(attempt.count) method(s) did not open the item; trying the next method"
            )
            return nil
        }
    }

    private func remember(_ method: ConcealedItemOpenMethod, seen: Bool, in context: ConcealedOpenContext) {
        rememberClick(
            on: context.item,
            via: method,
            seen: seen,
            isStandIn: context.planned?.isPress != method.isPress,
            button: context.mouseButton,
            fromAnotherDisplay: context.otherDisplay != nil,
            modified: !context.modifiers.isEmpty
        )
    }

    private func finishExhaustedConcealedAttempts(
        context: ConcealedOpenContext,
        revealToken: inout UInt64?,
        keptManualReveal: inout Bool
    ) -> MenuBarItemActivationOutcome {
        guard context.authorization.isStillAuthorized else {
            return .activationFailed
        }
        learnedOpenMethods.record(
            nil,
            for: context.identity,
            clickedWith: context.mouseButton,
            fromAnotherDisplay: context.otherDisplay != nil,
            modified: !context.modifiers.isEmpty
        )
        // R5: exhausted external triggers (URL activate-item, Launcher, App Intent, proxy-press)
        // hide immediately while retaining the learned-methods record above.
        guard context.trigger == .interactive else {
            MenuBarItemManager.diagLog.warning(
                "clickConcealedItem: no method opened the item for an external trigger; concealing immediately"
            )
            return .activationFailed
        }
        MenuBarItemManager.diagLog.warning(
            "clickConcealedItem: no method opened the item; leaving it shown in the menu bar"
        )
        let token = revealToken ?? context.controller.beginTemporaryItemReveal(
            context.item.uniqueIdentifier,
            grantID: context.mintedItemGrantID
        )
        revealToken = token
        context.controller.scheduleTemporaryItemConceal(context.item.uniqueIdentifier, token: token)
        keptManualReveal = true
        return .activationFailed
    }

    func revealAndPressConcealedItemOutcome(
        _ item: MenuBarItem,
        method: ConcealedItemOpenMethod,
        controller: any MenuBarSectionControlling,
        wasOwnerless: Bool,
        authorization: PressAuthorization,
        mintedItemGrantID: UInt64? = nil,
        priorSiblings: SiblingIdentityContext? = nil,
        revealToken: inout UInt64?
    ) async -> RevealClickAttemptOutcome {
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard method == .pressInPlace else {
            let outcome = await showConcealedItemMenuInPlaceOutcome(
                item, method: method, wasOwnerless: wasOwnerless, authorization: authorization, priorSiblings: priorSiblings
            )
            return await finishRevealClickOutcome(
                mapPressToRevealOutcome(outcome, method: method),
                item: item,
                controller: controller,
                revealToken: revealToken
            )
        }
        #if DEBUG
        _ = await (ConcealedPress.checkAnyMenuOpen ?? { await self.menuOpenMonitor.isAnyMenuOpen() })()
        #else
        _ = await menuOpenMonitor.isAnyMenuOpen()
        #endif
        if let reason = authorization.refusalReason() { return .refused(reason) }
        await ensureOwnedRevealSettled(
            for: item.uniqueIdentifier, controller: controller, grantID: mintedItemGrantID, revealToken: &revealToken
        )
        if let reason = authorization.refusalReason() { return .refused(reason) }
        let drawn = await waitUntilDrawn(item)
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard drawn || MenuBarItemImageCache.isMenuBarOnScreen(displayID: Self.currentActiveMenuBarDisplayID) else {
            return .notOpened
        }
        let pressOutcome = await pressConcealedItemExactlyOutcome(
            item, wasOwnerless: wasOwnerless, authorization: authorization, priorSiblings: priorSiblings
        )
        return await finishRevealClickOutcome(
            mapPressToRevealOutcome(pressOutcome, method: method),
            item: item,
            controller: controller,
            revealToken: revealToken
        )
    }

    private func mapPressToRevealOutcome(
        _ outcome: PressDispatchOutcome,
        method: ConcealedItemOpenMethod
    ) -> RevealClickAttemptOutcome {
        switch outcome {
        case let .delivered(reacted): .delivered(via: method, reacted: reacted)
        case let .refused(reason): .refused(reason)
        // Keep the item shown for a while: an app that was slow to answer may still open its menu from it.
        case .uncertain: .deliveredUnseen(method)
        case .notDispatched: .notOpened
        }
    }
}
