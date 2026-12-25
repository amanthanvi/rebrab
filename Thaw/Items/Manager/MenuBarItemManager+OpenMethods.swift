//
//  MenuBarItemManager+OpenMethods.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import ThawAXCore

extension MenuBarItemManager {
    func openMethodIdentity(for item: MenuBarItem) -> OpenMethodIdentity {
        let bundleURL = NSRunningApplication(processIdentifier: resolvedPID(for: item))?.bundleURL
        let version = bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleVersion"] as? String } ?? ""
        return OpenMethodIdentity(
            key: item.canonicalIdentifier,
            appVersion: version
        )
    }

    var learnedOpenMethods: LearnedOpenMethods {
        #if DEBUG
        if let suiteName = ConcealedPress.learnedOpenMethodsSuiteName,
           let defaults = UserDefaults(suiteName: suiteName)
        {
            return LearnedOpenMethods(defaults: defaults)
        }
        #endif
        return LearnedOpenMethods(defaults: defaultsStore)
    }

    /// The method expected to open item, or nil to try the usual order, which starts with a real click for a left one.
    ///
    /// A left click is a press when the item is known to answer one: Rebrab's own, one a press opened before, an Electron
    /// app's, which ignores posted clicks, or one whose app lists its menu. A press doesn't move the pointer.
    func plannedOpenMethod(
        for item: MenuBarItem,
        button: CGMouseButton,
        modifiers: ItemClickModifiers,
        onAnotherDisplay: Bool,
        now: ContinuousClock.Instant = .now
    ) async -> ConcealedItemOpenMethod? {
        guard modifiers.isEmpty, !onAnotherDisplay else { return nil }
        if button == .left, answersEveryPress(item) { return .pressInPlace }
        let identity = openMethodIdentity(for: item)
        let key = ClickMemory.Key(item: identity, isRightClick: button == .right)
        if let method = failureLedger.clicks.method(for: key, now: now) { return method }
        guard button == .left else { return nil }
        if let learned = learnedOpenMethods.method(for: identity) { return learned }
        if isElectronItem(item) { return .pressInPlace }
        guard await MenuBarAXQueries.statusItemsHaveMenus(pid: resolvedPID(for: item)) else { return nil }
        failureLedger.clicks.expectMenu(for: key, now: now)
        return .pressInPlace
    }

    /// Reaches a drawn item's owner once, by the planned method first, and returns whether it reacted.
    func deliverVisibleClick(
        _ item: MenuBarItem,
        with mouseButton: CGMouseButton,
        on otherDisplay: CGDirectDisplayID?,
        modifiers: ItemClickModifiers,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext?
    ) async throws -> Bool {
        if otherDisplay != nil { barSettling.note(.thawPressFlipsDisplay) }
        let method = await plannedOpenMethod(
            for: item,
            button: mouseButton,
            modifiers: modifiers,
            onAnotherDisplay: otherDisplay != nil
        )
        let order = ClickAttemptPolicy.order(
            button: mouseButton,
            modifiers: modifiers,
            onAnotherDisplay: otherDisplay != nil,
            method: method
        )
        let clicked: DeliveredClick
        do {
            clicked = try await ClickAim.$barDisplay.withValue(otherDisplay) {
                try await click(
                    item: item,
                    with: mouseButton,
                    order: order,
                    modifiers: modifiers,
                    priorSiblings: priorSiblings,
                    authorization: authorization
                )
            }
        } catch EventError.clickSubmittedAcknowledgmentLost {
            // macOS took the click, so it isn't a failure to retry.
            clicked = DeliveredClick(method: .revealAndClick, reaction: .unobserved)
        }
        // A right click on a drawn item is always the real one, so it says nothing about the menu in place.
        guard mouseButton == .left else { return clicked.reaction.didReact }
        rememberClick(
            on: item,
            via: clicked.method,
            seen: clicked.reaction.didReact,
            isStandIn: clicked.method.isPress != (order == .pressThenClick),
            button: mouseButton,
            fromAnotherDisplay: otherDisplay != nil,
            modified: !modifiers.isEmpty
        )
        return clicked.reaction.didReact
    }

    /// Presses a drawn Electron item through its app's own bar, unless a real click is what opens it. Nil means nothing was
    /// sent, so the ordinary click may follow.
    func pressVisibleElectronItem(
        _ item: MenuBarItem,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext?
    ) async -> PressDispatchOutcome? {
        let planned = await plannedOpenMethod(for: item, button: .left, modifiers: [], onAnotherDisplay: false)
        guard planned?.isPress == true else { return nil }
        let snapshot = ClickReactionVerifier.snapshot(for: item)
        let outcome = await pressItemViaAccessibilityOutcome(item, authorization: authorization, priorSiblings: priorSiblings)
            .watching(snapshot)
        switch outcome {
        case .delivered, .uncertain:
            rememberClick(
                on: item,
                via: .pressInPlace,
                seen: outcome.didReact,
                isStandIn: false,
                button: .left,
                fromAnotherDisplay: false,
                modified: false
            )
            return outcome
        case .refused:
            return outcome
        case .notDispatched:
            return nil
        }
    }

    /// Records what a delivered click on item showed, so the next one uses the method that works. Clicks from another
    /// display and clicks with modifiers use a fixed order, so they teach nothing. isStandIn says the planned method
    /// couldn't be sent and this one took its place.
    func rememberClick(
        on item: MenuBarItem,
        via method: ConcealedItemOpenMethod,
        seen: Bool,
        isStandIn: Bool,
        button: CGMouseButton,
        fromAnotherDisplay: Bool,
        modified: Bool,
        now: ContinuousClock.Instant = .now
    ) {
        // A cancelled wait for the reaction says nothing about the app.
        guard !fromAnotherDisplay, !modified, seen || !Task.isCancelled else { return }
        let identity = openMethodIdentity(for: item)
        let isLeft = button == .left
        let key = ClickMemory.Key(item: identity, isRightClick: !isLeft)
        if !isStandIn {
            failureLedger.clicks.note(
                method,
                seen: seen,
                isLearned: isLeft && learnedOpenMethods.method(for: identity)?.isPress == method.isPress,
                for: key,
                now: now
            )
        }
        // One slow menu mustn't leave an item that lists one on the real click, which moves the pointer, for later sessions.
        if seen, method.isPress || !failureLedger.clicks.listsMenu(for: key) {
            learnedOpenMethods.record(method, for: identity, clickedWith: button)
        }
    }

    /// Rebrab's own items and widgets act on every press, whether or not they show a window.
    private func answersEveryPress(_ item: MenuBarItem) -> Bool {
        item.isRebrabWidget || AXPrimitives.isOwnProcess(resolvedPID(for: item))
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
        let pressed: PressDispatchOutcome
        let usedOwnPress: Bool
        switch ownOutcome {
        case .delivered, .uncertain:
            #if DEBUG
            if ConcealedPress.ownOutcome != nil {
                return ownOutcome
            }
            #endif
            pressed = ownOutcome
            usedOwnPress = true
        case .refused:
            return ownOutcome
        case .notDispatched:
            let hostedOutcome = await dispatchHostedPress(
                item: item,
                match: match,
                context: context,
                isFolded: isFolded,
                authorization: authorization
            )
            #if DEBUG
            if ConcealedPress.hostedOutcome != nil {
                return hostedOutcome
            }
            #endif
            pressed = hostedOutcome
            usedOwnPress = false
        }
        let outcome = await pressed.watching(snapshot)
        MenuBarItemManager.diagLog.debug(
            "pressInPlace: pressed the item via \(usedOwnPress ? "own bar" : "hosted"); reacted=\(outcome.didReact)"
        )
        return outcome
    }
}
