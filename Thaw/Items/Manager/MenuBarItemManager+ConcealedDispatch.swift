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
        for attempt in plannedConcealedOpenAttempts(for: context) {
            guard authorization.isStillAuthorized else { return .activationFailed }
            let result = await runSingleConcealedAttempt(attempt: attempt, context: context, revealToken: &revealToken)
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
        return finishExhaustedConcealedAttempts(context: context, revealToken: &revealToken, keptManualReveal: &keptManualReveal)
    }

    private var learnedOpenMethods: LearnedOpenMethods {
        #if DEBUG
        if let suiteName = ConcealedPress.learnedOpenMethodsSuiteName,
           let defaults = UserDefaults(suiteName: suiteName)
        {
            return LearnedOpenMethods(defaults: defaults)
        }
        #endif
        return .standard
    }

    private func plannedConcealedOpenAttempts(for context: ConcealedOpenContext) -> [[ConcealedItemOpenMethod]] {
        let learned = learnedOpenMethods.method(for: context.identity)
        let showInMenuBar = appState?.settings.thawBar.openHiddenItemsInMenuBar ?? false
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
            learnedOpenMethods.record(
                opened,
                for: context.identity,
                clickedWith: context.mouseButton,
                fromAnotherDisplay: context.otherDisplay != nil,
                modified: !context.modifiers.isEmpty
            )
            return .completed(reactionObserved: context.modifiers.isEmpty || menusOpenedByClick[key]?.isEmpty == false)
        case .submittedUnacknowledged:
            MenuBarItemManager.diagLog.warning(
                "clickConcealedItem: an attempt of \(attempt.count) method(s) submitted without acknowledgment; ending open plan"
            )
            return .completed(reactionObserved: false)
        case .widgetPressDelivered:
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
                mapPressToRevealOutcome(outcome, item: item, method: method),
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
        let drawn: Bool
        #if DEBUG
        drawn = await (ConcealedPress.waitForDrawn ?? {
            await MenuBarAXQueries.waitForDrawnStatusItem(pid: $0, timeout: Constants.MenuBarTuning.thawBarRevealAXWait)
        })(resolvedPID(for: item))
        #else
        drawn = await MenuBarAXQueries.waitForDrawnStatusItem(
            pid: resolvedPID(for: item),
            timeout: Constants.MenuBarTuning.thawBarRevealAXWait
        )
        #endif
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard drawn || MenuBarItemImageCache.isMenuBarOnScreen(displayID: Self.currentActiveMenuBarDisplayID) else {
            return .notOpened
        }
        let pressOutcome = await pressConcealedItemExactlyOutcome(
            item, wasOwnerless: wasOwnerless, authorization: authorization, priorSiblings: priorSiblings
        )
        return await finishRevealClickOutcome(
            mapPressToRevealOutcome(pressOutcome, item: item, method: method),
            item: item,
            controller: controller,
            revealToken: revealToken
        )
    }

    private func mapPressToRevealOutcome(
        _ outcome: PressDispatchOutcome,
        item: MenuBarItem,
        method: ConcealedItemOpenMethod
    ) -> RevealClickAttemptOutcome {
        switch outcome {
        case let .delivered(reacted): .delivered(to: item, via: method, reacted: reacted)
        case let .refused(reason): .refused(reason)
        case .uncertain: .refused(.uncertainDispatch)
        case .notDispatched: .notOpened
        }
    }

    func pressConcealedItemInPlaceOutcome(
        _ item: MenuBarItem,
        method: ConcealedItemOpenMethod = .pressInPlace,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext? = nil
    ) async -> PressDispatchOutcome {
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard mayStillPress(item) else { return .refused(.authorizationRevoked) }
        let context = siblingIdentityContext(for: item, merging: priorSiblings)
        let match = AXStatusItemMatch(
            item: item,
            hasKnownSiblings: context.hasKnownSiblings,
            hasDuplicateSiblingTitle: context.hasDuplicateSiblingTitle
        )
        let foldedSet: Set<String>
        #if DEBUG
        foldedSet = ConcealedPress.folded ?? appState?.nativeOverflowPresence.allFolded ?? []
        #else
        foldedSet = appState?.nativeOverflowPresence.allFolded ?? []
        #endif
        let isFolded = foldedSet.contains(item.canonicalIdentifier)
        if isFolded,
           !HostedPressRule.mayPressFolded(
               item,
               among: managedItems,
               retainedSnapshots: context.retainedSnapshots,
               pid: resolvedPID,
               read: context.lastRead
           )
        {
            return .refused(.folded)
        }
        if method == .showMenuInPlace {
            return await dispatchShowMenuInPlace(item: item, match: match, authorization: authorization)
        }
        return await dispatchOwnThenHostedPress(
            item: item,
            match: match,
            context: context,
            isFolded: isFolded,
            authorization: authorization
        )
    }

    private func dispatchOwnThenHostedPress(
        item: MenuBarItem,
        match: AXStatusItemMatch,
        context: SiblingIdentityContext,
        isFolded: Bool,
        authorization: PressAuthorization
    ) async -> PressDispatchOutcome {
        let snapshot = ClickReactionVerifier.snapshot(for: item)
        let ownOutcome = await dispatchOwnPress(item: item, authorization: authorization, priorSiblings: context)
        let usedOwnPress: Bool
        switch ownOutcome {
        case .delivered:
            #if DEBUG
            if ConcealedPress.ownOutcome != nil {
                return ownOutcome
            }
            #endif
            usedOwnPress = true
        case .refused, .uncertain:
            return ownOutcome
        case .notDispatched:
            let hostedOutcome = await dispatchHostedPress(
                item: item,
                match: match,
                context: context,
                isFolded: isFolded,
                authorization: authorization
            )
            guard case .delivered = hostedOutcome else { return hostedOutcome }
            #if DEBUG
            if ConcealedPress.hostedOutcome != nil {
                return hostedOutcome
            }
            #endif
            usedOwnPress = false
        }
        let reaction = await ClickReactionVerifier.verifyAllowingLateOpen(against: snapshot)
        MenuBarItemManager.diagLog.debug(
            "pressInPlace: pressed the item via \(usedOwnPress ? "own bar" : "hosted"); reacted=\(reaction.didReact)"
        )
        return .delivered(reactionObserved: reaction.didReact)
    }
}
