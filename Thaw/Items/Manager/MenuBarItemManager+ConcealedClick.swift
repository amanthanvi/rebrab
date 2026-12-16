//
//  MenuBarItemManager+ConcealedClick.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import CoreGraphics
import MenuBarModel

// MARK: - Concealed Item Click

extension MenuBarItemManager {
    /// Opens a concealed item without lending it a seat beside Thaw's icon:
    /// every method presses or reveals the item where it sits. Apps answer
    /// different methods, so they are tried cheapest-first and the one that
    /// worked is remembered. Electron tray items take an AX press.
    /// Returns .completed or .activationFailed; callers that only want the click can ignore it.
    ///
    /// modifiers (search's ⌥ variants, QS-005) make it a real click or nothing: no press, no learned method, no AX
    /// press for an Electron item, and nothing learned from it. When the click is refused it fails; it is never retried
    /// as a plain click, which would do the wrong action.
    @MainActor
    @discardableResult
    func clickConcealedItem(
        item: MenuBarItem,
        with mouseButton: CGMouseButton,
        on displayID: CGDirectDisplayID,
        foldedOrigin: Bool = false,
        modifiers: ItemClickModifiers = [],
        authorization providedAuthorization: PressAuthorization? = nil,
        mintedItemGrantID providedMintedGrantID: UInt64? = nil,
        deputy: DeputyAdmission? = nil,
        priorSiblings: SiblingIdentityContext? = nil,
        trigger: ItemActivationTrigger = .interactive
    ) async -> MenuBarItemActivationOutcome {
        #if DEBUG
        if let result = MenuBarItemActivationTesting.intercept?(self, item, displayID, mouseButton, modifiers) { return result }
        #endif
        let withdrawn = withdrawnAppleItems.contains(item.canonicalIdentifier)
        let wasOwnerless = withdrawn || RebrabSectionController.isOwnerless(item)
        let capturedSiblings = siblingIdentityContext(for: item, merging: priorSiblings)
        repairs.interruptAutomaticWork(by: .userClickedItem)
        // Whether an ownerless snapshot resolves to its app's one process (resolvedForClick) is judged before anything
        // else is read, and acted on once the defer that ends a grant the caller minted is armed.
        let resolved = withdrawn ? RebrabSectionController.withoutProcess(item) : resolvedForClick(item)
        guard let manager = appState?.menuBarManager else { return .activationFailed }
        let controller = manager.sectionController, gate = manager.revealGate
        let preGen = gate.securityGeneration, preZen = gate.zenStarts
        var owned = OwnedPressRevealState(
            identifier: item.uniqueIdentifier,
            mintedItemGrantID: providedMintedGrantID
        )
        defer { finishOwnedPressReveal(owned, controller: controller, gate: gate) }
        guard !(await refusesFoldedClick(item, foldedOrigin: foldedOrigin, on: displayID)), let item = resolved else { return .activationFailed }
        owned.identifier = item.uniqueIdentifier
        let isAtFrame = !withdrawn && isOpenableAtFrame(item, foldedOrigin: foldedOrigin, on: displayID, controller: controller)
        guard let admitted = await resolvePressAuthorization(
            for: item,
            isConcealed: !isAtFrame,
            gate: gate,
            providedAuthorization: providedAuthorization,
            providedMintedGrantID: providedMintedGrantID,
            prePreflightGeneration: preGen,
            prePreflightZen: preZen,
            deputy: deputy,
            trigger: trigger
        ) else { return .activationFailed }
        owned.mintedItemGrantID = admitted.mintedItemGrantID
        guard let target = await authorizedClickTarget(item, controller: controller, authorization: admitted.authorization, owned: &owned) else { return .activationFailed }
        let outcome = await dispatchAuthorizedClick(
            item: target,
            mouseButton: mouseButton,
            displayID: displayID,
            foldedOrigin: foldedOrigin,
            modifiers: modifiers,
            wasOwnerless: wasOwnerless,
            isAtFrame: isAtFrame,
            authorization: admitted.authorization,
            mintedItemGrantID: owned.mintedItemGrantID,
            controller: controller,
            priorSiblings: capturedSiblings,
            revealToken: &owned.revealToken,
            keptManualReveal: &owned.keptManualReveal,
            trigger: trigger
        )
        if case .completed = outcome { owned.didComplete = true }
        return outcome
    }

    func isOpenableAtFrame(
        _ item: MenuBarItem,
        foldedOrigin: Bool,
        on displayID: CGDirectDisplayID,
        controller: any MenuBarSectionControlling
    ) -> Bool {
        Self.opensAtItsFrame(
            section: controller.section(for: item),
            isEffectivelyConcealed: controller.isEffectivelyConcealed(item),
            isNotShown: itemsNotShownOnBarTags.contains(item.tag),
            isFolded: requiresOverflowOpening(item, foldedOrigin: foldedOrigin, on: displayID)
        )
    }

    private func dispatchAuthorizedClick(
        item: MenuBarItem,
        mouseButton: CGMouseButton,
        displayID: CGDirectDisplayID,
        foldedOrigin: Bool,
        modifiers: ItemClickModifiers,
        wasOwnerless: Bool,
        isAtFrame: Bool,
        authorization: PressAuthorization,
        mintedItemGrantID: UInt64?,
        controller: any MenuBarSectionControlling,
        priorSiblings: SiblingIdentityContext,
        revealToken: inout UInt64?,
        keptManualReveal: inout Bool,
        trigger: ItemActivationTrigger
    ) async -> MenuBarItemActivationOutcome {
        if isAtFrame {
            guard !requiresOverflowOpening(item, foldedOrigin: foldedOrigin, on: displayID) else { return .activationFailed }
            return await clickVisibleItemAtFrame(
                item,
                with: mouseButton,
                on: displayID != Self.currentActiveMenuBarDisplayID ? displayID : nil,
                modifiers: modifiers,
                authorization: authorization,
                controller: controller,
                priorSiblings: priorSiblings,
                trigger: trigger
            )
        }
        let menusBefore = ownerMenuWindowIDs(item)
        if let toggleOutcome = await closeOpenMenuIfNeeded(
            item: item,
            mouseButton: mouseButton,
            modifiers: modifiers,
            wasOwnerless: wasOwnerless,
            menusBefore: menusBefore,
            authorization: authorization,
            mintedItemGrantID: mintedItemGrantID,
            controller: controller,
            priorSiblings: priorSiblings,
            revealToken: &revealToken,
            keptManualReveal: &keptManualReveal,
            trigger: trigger
        ) {
            return toggleOutcome
        }
        return await runConcealedOpenAttempts(
            item: item,
            mouseButton: mouseButton,
            displayID: displayID,
            foldedOrigin: foldedOrigin,
            modifiers: modifiers,
            wasOwnerless: wasOwnerless,
            menusBefore: menusBefore,
            authorization: authorization,
            mintedItemGrantID: mintedItemGrantID,
            controller: controller,
            priorSiblings: priorSiblings,
            revealToken: &revealToken,
            keptManualReveal: &keptManualReveal,
            trigger: trigger
        )
    }

    /// Active menu-bar display ID, routed through a Debug-only controlled fixture in unit tests
    /// so all concealed-click display checks observe one consistent display.
    static var currentActiveMenuBarDisplayID: CGDirectDisplayID {
        #if DEBUG
        if let override = ConcealedPress.activeMenuBarDisplayID {
            return override()
        }
        #endif
        return Bridging.activeMenuBarDisplayID
    }

    /// The owner's windows on screen at pop-up menu level. Not the status bar
    /// level, which also holds the owner's own icons.
    func ownerMenuWindowIDs(_ item: MenuBarItem) -> Set<CGWindowID> {
        #if DEBUG
        if let override = ConcealedPress.ownerMenuWindowIDs {
            return override(item)
        }
        #endif
        let pids = item.reactionPIDs
        let windowIDs = Bridging.getWindowList(option: .onScreen)
        let windows = autoreleasepool {
            WindowInfo.createWindows(from: windowIDs).filter { window in
                pids.contains(window.ownerPID) && WindowLevelPredicates.isPopUpMenu(layer: window.layer)
            }
        }
        return Set(windows.map(\.windowID))
    }

    func showConcealedItemMenuInPlaceOutcome(
        _ item: MenuBarItem,
        method: ConcealedItemOpenMethod,
        wasOwnerless: Bool,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext? = nil
    ) async -> PressDispatchOutcome {
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard let target = await exactPressTarget(for: item, wasOwnerless: wasOwnerless) else {
            return .notDispatched
        }
        return await pressConcealedItemInPlaceOutcome(target, method: method, authorization: authorization, priorSiblings: priorSiblings)
    }

    /// A folded tile can only be opened by making room for a positively identified item.
    /// Never press the shared stack or reinterpret a stale tile as an ordinary Visible one.
    func refusesFoldedClick(_ item: MenuBarItem, foldedOrigin: Bool = false, on displayID: CGDirectDisplayID? = nil) async -> Bool {
        guard isFoldedTile(item, foldedOrigin: foldedOrigin) else { return false }
        guard let displayID, isFoldedTile(item), canOpenFoldedItem(item, on: displayID) else {
            Self.diagLog.info("clickConcealedItem: no verified way to make room for this folded item")
            return true
        }
        return false
    }

    func requiresOverflowOpening(_ item: MenuBarItem, foldedOrigin: Bool, on displayID: CGDirectDisplayID) -> Bool {
        isFoldedTile(item, foldedOrigin: foldedOrigin) || automaticOverflowIdentifiers(on: displayID).contains(item.canonicalIdentifier)
    }

    /// Whether a tile was folded when drawn or macOS is folding it on any display now.
    func isFoldedTile(_ item: MenuBarItem, foldedOrigin: Bool = false) -> Bool {
        let folded: Set<String>
        #if DEBUG
        folded = ConcealedPress.folded ?? appState?.nativeOverflowPresence.allFolded ?? []
        #else
        folded = appState?.nativeOverflowPresence.allFolded ?? []
        #endif
        return foldedOrigin || folded.contains(item.canonicalIdentifier)
    }

    /// Whether a click opens item as a drawn Visible item, at its frame: in Visible, not concealed, drawn on the bar, and not
    /// folded behind macOS's ». A folded item's frame is the overflow stack, under the », where a click lands on something
    /// else.
    nonisolated static func opensAtItsFrame(section: MenuBarSectionName, isEffectivelyConcealed: Bool, isNotShown: Bool, isFolded: Bool) -> Bool {
        section == .visible && !isEffectivelyConcealed && !isNotShown && !isFolded
    }

    /// Right before a press, after any wait: whether the reveal lock still lets the item open. A relock or a grant
    /// running out while the bar drew it stops the press (MB-SEC-056).
    func mayStillPress(_ item: MenuBarItem) -> Bool {
        appState?.menuBarManager.revealGate.needsItemGrant(item.uniqueIdentifier) != true
    }

    func dispatchShowMenuInPlace(
        item: MenuBarItem,
        match: AXStatusItemMatch,
        authorization: PressAuthorization
    ) async -> PressDispatchOutcome {
        #if DEBUG
        if let overrideOutcome = ConcealedPress.showMenuOutcome {
            return await overrideOutcome(item, resolvedPID(for: item), authorization)
        }
        if let overrideBool = ConcealedPress.showMenu {
            if let reason = authorization.refusalReason() { return .refused(reason) }
            let reacted = await overrideBool(item, resolvedPID(for: item))
            return reacted ? .delivered(reactionObserved: true) : .notDispatched
        }
        #endif
        return await InPlaceMenuOpener.showMenu(
            for: item,
            pid: resolvedPID(for: item),
            match: match,
            authorization: authorization
        )
    }

    func dispatchOwnPress(
        item: MenuBarItem,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext
    ) async -> PressDispatchOutcome {
        #if DEBUG
        if let overrideOutcome = ConcealedPress.ownOutcome {
            return await overrideOutcome(item, authorization)
        }
        if let overrideBool = ConcealedPress.own {
            if let reason = authorization.refusalReason() { return .refused(reason) }
            return await overrideBool(item) ? .delivered(reactionObserved: false) : .notDispatched
        }
        #endif
        return await pressItemViaAccessibilityOutcome(item, authorization: authorization, priorSiblings: priorSiblings)
    }

    func dispatchHostedPress(
        item: MenuBarItem,
        match: AXStatusItemMatch,
        context: SiblingIdentityContext,
        isFolded: Bool,
        authorization: PressAuthorization
    ) async -> PressDispatchOutcome {
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard HostedPressRule.mayPressHosted(
            item,
            among: managedItems,
            retainedSnapshots: context.retainedSnapshots,
            pid: resolvedPID,
            read: context.lastRead,
            requireRead: isFolded
        ) else {
            return .notDispatched
        }
        let pid = resolvedPID(for: item)
        #if DEBUG
        if let overrideOutcome = ConcealedPress.hostedOutcome {
            return await overrideOutcome(pid, authorization)
        }
        if let overrideBool = ConcealedPress.hosted {
            if let reason = authorization.refusalReason() { return .refused(reason) }
            return await overrideBool(pid) ? .delivered(reactionObserved: false) : .notDispatched
        }
        #endif
        return await MenuBarAXQueries.pressHostedItem(
            sourcePID: pid,
            match: match,
            authorization: authorization
        )
    }
}
