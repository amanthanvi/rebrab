//
//  MenuBarItemManager+Clicking.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa

// @preconcurrency retained: CoreGraphics event types (CGEventSource/CGEvent) are
// still not Sendable-annotated in the macOS 26/27 SDK, yet are used off the main
// actor under OSAllocatedUnfairLock for menu-bar event posting. Removing the shim
// would force @unchecked Sendable wrappers. Drop this once Apple annotates them.
@preconcurrency import CoreGraphics
import MenuBarModel
import ThawAXCore

// MARK: - Clicking Items

extension MenuBarItemManager {
    /// How many mouse-up events a single synthetic click posts.
    ///
    /// Owners occasionally miss the first release and go on believing the
    /// button is still held, which leaves the item wedged in a pressed state.
    /// A second release costs nothing when the first one landed, so it is
    /// always sent.
    private static let clickMouseUpCount = 2

    struct VerifiedClickAim: Sendable {
        let clickPoint: CGPoint
        let hitTestPoint: CGPoint
        let match: AXStatusItemMatch
        let verifiedElement: MenuBarItemDirectPresser.VerifiedAimElement
    }

    /// Synthesizes one click on item and waits for its owner to take
    /// delivery of both halves.
    ///
    /// - Parameters:
    ///   - item: The item the click is aimed at.
    ///   - mouseButton: Which button to press and release.
    ///   - modifiers: The modifier flags both halves carry (ItemClickModifiers).
    func postClickEvents(
        item: MenuBarItem,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext? = nil
    ) async throws {
        // Try to acquire semaphore with timeout. 3.5 s covers legitimate slow
        // operations (adaptive click cap is 1000 ms × 2 for double mouseUp =
        // ~2 s of event work plus overhead).
        var acquiredSemaphore = false
        do {
            try await eventSemaphore.wait(timeout: .milliseconds(3500))
            acquiredSemaphore = true
        } catch is SimpleSemaphore.TimeoutError {
            MenuBarItemManager.diagLog.error("eventSemaphore timed out (3.5s) in postClickEvents for \(item.logString)")
            throw EventError.cannotComplete
        }
        defer {
            if acquiredSemaphore {
                await eventSemaphore.signal()
            }
        }

        guard authorization.isStillAuthorized else { throw EventError.authorizationRevoked }
        let aim = try await verifiedClickAim(for: item, priorSiblings: priorSiblings)
        // Recheck after clickFrame's AX reads and BEFORE spending click budget or warping the pointer.
        guard authorization.isStillAuthorized else { throw EventError.authorizationRevoked }
        guard Self.takeSyntheticClickBudget() else {
            MenuBarItemManager.diagLog.error("postClickEvents: synthetic click budget spent; not clicking \(item.logString)")
            throw EventError.cannotComplete
        }
        let pointer = resolvedClickPointer()
        let restoreLocation = pointer.isInjected ? .zero : try getMouseLocation()
        try await deliverParkedClick(
            item: item,
            aim: aim,
            restoreLocation: restoreLocation,
            mouseButton: mouseButton,
            modifiers: modifiers,
            authorization: authorization,
            pointer: pointer
        )
    }

    private func deliverParkedClick(
        item: MenuBarItem,
        aim: VerifiedClickAim,
        restoreLocation: CGPoint,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        authorization: PressAuthorization,
        pointer: (value: ClickPointer, isInjected: Bool)
    ) async throws {
        let source = try getEventSource()
        if !pointer.isInjected {
            try stopSuppressingLocalEvents()
        }
        let timeout = clickTimeouts.timeout(for: item.tag)
        MenuBarItemManager.diagLog.debug("postClickEvents: using timeout \(Int(timeout.milliseconds))ms for \(item.logString)")
        let clickEvents = try CGEvent.menuBarItemClick(on: item, at: aim.clickPoint, button: mouseButton, modifiers: modifiers, source: source)
        let syncVerifyIdentity = Self.makeSyncIdentityVerifier(item: item, aim: aim)
        // Park the cursor on the click point and let the Window Server take the
        // warp, or the event routes by the old position (e.g. the Apple menu).
        try await Self.withPointerParked(at: aim.clickPoint, restoringTo: restoreLocation, pointer: pointer.value) {
            try await verifyPostSettleTarget(
                item: item,
                aim: aim,
                authorization: authorization
            )
            try await deliverAuthorizedClickEvents(
                clickEvents,
                to: item,
                timeout: timeout,
                mouseUpCount: Self.clickMouseUpCount,
                authorization: authorization,
                verifyIdentity: syncVerifyIdentity,
                settleAfterMouseUp: pointer.value.settle
            )
        }
    }

    private func verifyPostSettleTarget(
        item: MenuBarItem,
        aim: VerifiedClickAim,
        authorization: PressAuthorization
    ) async throws {
        guard authorization.isStillAuthorized else { throw EventError.authorizationRevoked }
        guard await MenuBarItemDirectPresser.verifyPostSettleAim(
            aim.hitTestPoint,
            expected: aim.verifiedElement,
            for: item,
            match: aim.match
        ) != nil else {
            MenuBarItemManager.diagLog.warning(
                "postClickEvents: target reflowed during pointer settle at (\(Int(aim.hitTestPoint.x)), \(Int(aim.hitTestPoint.y))); refusing click"
            )
            throw EventError.identityUnverified(item)
        }
    }

    private func resolvedClickPointer() -> (value: ClickPointer, isInjected: Bool) {
        #if DEBUG
        if let hook = Self.syntheticPointerOverride {
            return (
                ClickPointer(warp: hook.warp, hide: hook.hide, show: hook.show, settle: hook.settle),
                true
            )
        }
        if Self.isRunningInTestHost {
            return (
                ClickPointer(
                    warp: { _ in Self.reportForbiddenLiveInput("Forbidden live cursor warp reached from test host without syntheticPointerOverride") },
                    hide: {},
                    show: {},
                    settle: {}
                ),
                true
            )
        }
        #endif
        return (ClickPointer.live { await self.eventSleep(for: .milliseconds(10)) }, false)
    }

    /// Re-reads `item`'s frame now, merges freshly observed siblings, verifies its drawn seat
    /// against sibling AX frames, resolves the single click point once, and performs live AX
    /// hit-test verification at the AX-space drawn copy before spending click budget or warping.
    private func verifiedClickAim(
        for item: MenuBarItem,
        priorSiblings: SiblingIdentityContext? = nil
    ) async throws -> VerifiedClickAim {
        let context = siblingIdentityContext(for: item, merging: priorSiblings)
        let fresh = try await ClickBoundsRead.currentMatch(
            for: item,
            hasKnownSiblings: context.hasKnownSiblings,
            hasDuplicateSiblingTitle: context.hasDuplicateSiblingTitle
        )
        let hasSiblings = context.hasKnownSiblings || fresh.observedHasSiblings
        let hasDuplicate = context.hasDuplicateSiblingTitle || fresh.observedHasDuplicateTitle
        let aimedBounds = try await resolveAimedClickBounds(
            for: item,
            fresh: fresh,
            hasSiblings: hasSiblings,
            hasDuplicate: hasDuplicate
        )
        let baseMatch = AXStatusItemMatch(
            item: item,
            hasKnownSiblings: hasSiblings,
            hasDuplicateSiblingTitle: hasDuplicate
        )
        let hitTestPoint = aimedBounds.center
        let clickPoint = ClickAim.point(for: aimedBounds)
        guard let verifiedElement = await MenuBarItemDirectPresser.verifyAimPoint(
            hitTestPoint,
            for: item,
            match: baseMatch
        ) else {
            MenuBarItemManager.diagLog.warning(
                "postClickEvents: hit-test at (\(Int(hitTestPoint.x)), \(Int(hitTestPoint.y))) failed positive identity; not clicking"
            )
            throw EventError.identityUnverified(item)
        }
        let match = baseMatch.pinningExplicitIdentifier(verifiedElement.observedExplicitIdentifier)
        MenuBarItemManager.diagLog.debug(
            "postClickEvents: aiming at (\(Int(clickPoint.x)), \(Int(clickPoint.y)))"
        )
        return VerifiedClickAim(
            clickPoint: clickPoint,
            hitTestPoint: hitTestPoint,
            match: match,
            verifiedElement: verifiedElement
        )
    }

    /// Opens an item's menu from Search or a per-item hotkey, using the same
    /// section-based dispatch as the Bar and overlay.
    ///
    /// This deliberately does not consult Bridging.isWindowOnScreen. macOS 27
    /// status items carry synthetic window IDs minted by
    /// MenuBarItemAXProvider, which are never in the window server's
    /// on-screen list, so that test answers false for every item and cannot
    /// separate a visible one from a concealed one.
    ///
    /// - Parameters:
    ///   - item: The menu bar item to activate.
    ///   - displayID: The display whose menu bar hosts the item. Falls back to
    ///     the display currently showing the menu bar when the caller has none.
    /// - Returns: .completed or .activationFailed.
    @discardableResult
    func activate(
        item: MenuBarItem,
        on displayID: CGDirectDisplayID?,
        authorization: PressAuthorization? = nil,
        mintedItemGrantID: UInt64? = nil,
        deputy: DeputyAdmission? = nil,
        trigger: ItemActivationTrigger = .interactive
    ) async -> MenuBarItemActivationOutcome {
        #if DEBUG
        if let result = MenuBarItemActivationTesting.intercept?(self, item, displayID, .left, []) { return result }
        #endif
        let resolvedDisplay: CGDirectDisplayID?
        #if DEBUG
        if let override = ConcealedPress.activationDisplay {
            resolvedDisplay = displayID ?? override()
        } else {
            resolvedDisplay = displayID ?? NSScreen.screenWithActiveMenuBar?.displayID ?? NSScreen.main?.displayID
        }
        #else
        resolvedDisplay = displayID ?? NSScreen.screenWithActiveMenuBar?.displayID ?? NSScreen.main?.displayID
        #endif
        guard let targetDisplayID = resolvedDisplay else {
            if let mintedItemGrantID {
                appState?.menuBarManager.revealGate.endItemGrant(
                    SectionLayoutRecord.key(item.uniqueIdentifier),
                    id: mintedItemGrantID
                )
            }
            MenuBarItemManager.diagLog.error(
                "Cannot activate \(item.logString): no display resolved"
            )
            return .activationFailed
        }
        return await clickConcealedItem(
            item: item,
            with: .left,
            on: targetDisplayID,
            authorization: authorization,
            mintedItemGrantID: mintedItemGrantID,
            deputy: deputy,
            trigger: trigger
        )
    }

    /// Returns whether the item's owning app is an Electron app, detected by the
    /// presence of the bundled Electron framework. Such apps ignore synthetic
    /// mouse clicks on their tray icon and must be opened via an AX press.
    func isElectronItem(_ item: MenuBarItem) -> Bool {
        #if DEBUG
        if let override = ConcealedPress.isElectron { return override(item) }
        #endif
        let pid = resolvedPID(for: item)
        guard let bundleURL = NSRunningApplication(processIdentifier: pid)?.bundleURL else {
            return false
        }
        let electronFramework = bundleURL.appendingPathComponent(
            "Contents/Frameworks/Electron Framework.framework"
        )
        return FileManager.default.fileExists(atPath: electronFramework.path)
    }

    /// A click or press the owner took, and what it was seen doing.
    struct DeliveredClick {
        /// `.revealAndClick` for a posted click, `.pressInPlace` for a press.
        let method: ConcealedItemOpenMethod
        let reaction: ClickReactionVerifier.Reaction
    }

    /// Clicks a menu bar item and reports what its owner did about it.
    ///
    /// The owner is reached once. order says which way goes first; the other
    /// runs only when the first sent nothing. A click that can't be sent is
    /// retried up to maxAttempts times before that.
    ///
    /// - Parameters:
    ///   - item: The item to click.
    ///   - mouseButton: Which button to click it with.
    ///   - skipInputPause: Post right away instead of first waiting for the
    ///     user to stop driving the pointer.
    ///   - maxAttempts: Maximum number of click attempts (default 3).
    ///   - order: Which way goes first (`ClickAttemptPolicy.order`).
    ///   - modifiers: The modifier flags the click's events carry, none by default. A press can't carry
    ///     them, so a click with any must be `.clickOnly` (ItemClickModifiers).
    /// - Returns: How the owner was reached and what it was observed to do in
    ///   response. Callers that need the window the click opened can read it
    ///   from here instead of scanning for it themselves.
    func click(
        item: MenuBarItem,
        with mouseButton: CGMouseButton,
        skipInputPause: Bool = false,
        maxAttempts: Int = 3,
        order: ClickAttemptPolicy.Order,
        modifiers: ItemClickModifiers = [],
        priorSiblings: SiblingIdentityContext? = nil,
        authorization: PressAuthorization
    ) async throws -> DeliveredClick {
        guard appState != nil else { throw EventError.cannotComplete }
        guard authorization.isStillAuthorized else { throw EventError.authorizationRevoked }
        let preWaitSiblings = siblingIdentityContext(for: item, merging: priorSiblings)
        let shouldSkipInputPause: Bool
        #if DEBUG
        shouldSkipInputPause = skipInputPause || ConcealedPress.skipInputPause
        #else
        shouldSkipInputPause = skipInputPause
        #endif
        if !shouldSkipInputPause { try await waitForUserToPauseInput() }
        guard authorization.isStillAuthorized else { throw EventError.authorizationRevoked }

        MenuBarItemManager.diagLog.info("Clicking the item with the \(mouseButton == .left ? "left" : mouseButton == .right ? "right" : "other") button")

        let press = { try await self.runDirectPressRung(item: item, priorSiblings: preWaitSiblings, authorization: authorization) }
        if order == .pressThenClick, let pressed = try await press() { return pressed }
        guard authorization.isStillAuthorized else { throw EventError.authorizationRevoked }
        do {
            let reaction = try await postRealClick(
                item: item,
                mouseButton: mouseButton,
                modifiers: modifiers,
                maxAttempts: maxAttempts,
                priorSiblings: preWaitSiblings,
                authorization: authorization
            )
            return DeliveredClick(method: .revealAndClick, reaction: reaction)
        } catch let error as EventError where order == .clickThenPress && error.sentNothing {
            guard !Task.isCancelled, let pressed = try await press() else { throw error }
            return pressed
        }
    }

    private func postRealClick(
        item: MenuBarItem,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        maxAttempts: Int,
        priorSiblings: SiblingIdentityContext,
        authorization: PressAuthorization
    ) async throws -> ClickReactionVerifier.Reaction {
        guard let appState else { throw EventError.cannotComplete }
        appState.hidEventManager.stopAll()
        defer { appState.hidEventManager.startAll() }

        let attemptBudget = ClickAttemptPolicy.attemptBudget(
            ownerUnresponsive: failureLedger.isUnresponsive(item),
            maxAttempts: maxAttempts
        )
        return try await runSyntheticClickAttempts(
            item: item,
            mouseButton: mouseButton,
            modifiers: modifiers,
            attemptBudget: attemptBudget,
            priorSiblings: priorSiblings,
            authorization: authorization
        )
    }
}
