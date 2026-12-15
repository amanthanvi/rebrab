//
//  MenuBarItemManager+PressBounds.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@preconcurrency import CoreGraphics
import Foundation
import MenuBarModel
import os.lock

extension MenuBarItemManager {
    #if DEBUG
    /// Test-only pointer and settle hook so synthetic click tests never warp the live cursor
    /// or post live HID input even when a mutation removes a guard.
    nonisolated struct SyntheticPointerHook: Sendable {
        var warp: @Sendable (CGPoint) -> Void
        var hide: @Sendable () -> Void
        var show: @Sendable () -> Void
        var settle: @Sendable () async -> Void
    }

    /// True whenever executing inside the XCTest / Swift Testing host so no test or broken
    /// mutation can ever post real HID input or warp the real pointer.
    nonisolated static var isRunningInTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    @TaskLocal nonisolated static var syntheticPointerOverride: SyntheticPointerHook?
    /// Test hook replacing `SyntheticClickBudgetStore.shared.take()` without altering production signatures.
    @TaskLocal nonisolated static var syntheticBudgetOverride: (@Sendable () -> Bool)?
    /// Test hook replacing the real `CGEvent.post` inside `makeEntryEventTap` without bypassing tap wiring.
    @TaskLocal nonisolated static var entryTapPostOverride: (@Sendable () -> Void)?
    /// Test hook replacing unconditional session-level event posts (such as post-down mouse-up release).
    @TaskLocal nonisolated static var sessionEventPostOverride: (@Sendable (CGEvent) -> Void)?
    /// Test hook driving `makeEntryEventTap` directly inside `performEventContinuationOperation` without Mach ports.
    @TaskLocal nonisolated static var eventContinuationRunnerOverride: (@Sendable (EventContinuationContext, EventContinuationState) async throws -> Void)?
    /// Optional test-host failure recorder invoked if live HID posting or cursor warping is reached without an override.
    @TaskLocal nonisolated static var onForbiddenLivePost: (@Sendable (String) -> Void)?
    /// Low-level fallback sink reached ONLY if the test-host guard itself were bypassed, keeping guard tests offline.
    @TaskLocal nonisolated static var lowLevelPostFallbackSinkForTesting: (@Sendable (CGEvent, EventTap.Location) -> Void)?

    nonisolated static func reportForbiddenLiveInput(_ message: String) {
        if let recorder = onForbiddenLivePost {
            recorder(message)
        } else {
            preconditionFailure(message)
        }
    }
    #endif

    /// Returns the current bounds for the given item using the refusal-only move-guard
    /// matcher (used by `isItemBlocked` and blocked-move preflight, never for pressing).
    nonisolated func getMoveGuardBounds(for item: MenuBarItem) async throws -> CGRect {
        let refreshed = await MenuBarItem.getMenuBarItems(option: .onScreen)
        return try Self.moveGuardBounds(for: item, among: refreshed)
    }

    /// Strict positive-identity bounds lookup for presses and clicks (wringer 02#5),
    /// returning the matched item along with freshly observed same-owner sibling evidence.
    static nonisolated func pressBoundsMatch(
        for item: MenuBarItem,
        among refreshed: [MenuBarItem],
        hasKnownSiblings: Bool = false,
        hasDuplicateSiblingTitle: Bool = false
    ) throws -> ClickBoundsRead.FreshBoundsMatch {
        let freshSameOwner = PositiveItemIdentity.sameOwnerFreshItems(for: item, among: refreshed)
        let observedHasSiblings = hasKnownSiblings || freshSameOwner.count > 1
        let observedHasDuplicate = hasDuplicateSiblingTitle
            || freshSameOwner.count { $0.tag.canonicalTitle == item.tag.canonicalTitle } > 1
        if let matched = PositiveItemIdentity.matchFreshItem(
            for: item,
            among: refreshed,
            hasKnownSiblings: observedHasSiblings,
            hasDuplicateSiblingTitle: observedHasDuplicate
        ) {
            return ClickBoundsRead.FreshBoundsMatch(
                matchedItem: matched,
                bounds: matched.bounds,
                freshSameOwnerItems: freshSameOwner,
                observedHasSiblings: observedHasSiblings,
                observedHasDuplicateTitle: observedHasDuplicate
            )
        }
        let sameOwnerPresent = !freshSameOwner.isEmpty || refreshed.contains {
            !$0.isSystemClone && !$0.isNativeOverflowControl && $0.hasSameOwner(as: item)
        }
        throw sameOwnerPresent ? EventError.identityUnverified(item) : EventError.missingItemBounds(item)
    }

    /// Strict positive-identity bounds lookup for presses and clicks (wringer 02#5).
    /// Never uses positional `nearestSameOwnerMatch` guessing.
    static nonisolated func pressBounds(
        for item: MenuBarItem,
        among refreshed: [MenuBarItem],
        hasKnownSiblings: Bool = false,
        hasDuplicateSiblingTitle: Bool = false
    ) throws -> CGRect {
        try pressBoundsMatch(
            for: item,
            among: refreshed,
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
        ).bounds
    }

    /// Refusal-guard bounds lookup for `isItemBlocked` and automatic-move parked detection.
    /// Never called by click or press paths.
    static nonisolated func moveGuardBounds(for item: MenuBarItem, among refreshed: [MenuBarItem]) throws -> CGRect {
        if let refreshedItem = refreshed.first(where: { $0.windowID == item.windowID && $0.tag == item.tag }) ??
            refreshed.first(where: { $0.tag.matchesIgnoringWindowID(item.tag) && !$0.isSystemClone && !$0.isNativeOverflowControl }) ??
            refreshed.first(where: { $0.tag.matchesIgnoringWindowID(item.tag) }) ??
            nearestSameOwnerMatch(for: item, in: refreshed)
        {
            return refreshedItem.bounds
        }
        throw EventError.missingItemBounds(item)
    }

    /// Compatibility alias retained for existing move-guard callers.
    static nonisolated func currentBounds(for item: MenuBarItem, among refreshed: [MenuBarItem]) throws -> CGRect {
        try moveGuardBounds(for: item, among: refreshed)
    }

    /// Positional fallback restricted strictly to move-guard refusal checks (`isItemBlocked`
    /// and automatic-move blocked-item detection). Never used for pressing or clicking.
    private static nonisolated func nearestSameOwnerMatch(
        for item: MenuBarItem,
        in refreshed: [MenuBarItem]
    ) -> MenuBarItem? {
        guard !item.tag.isNonConcealableSystemItem else { return nil }
        guard item.bounds.width > 0 else { return nil }
        let tolerance = max(item.bounds.width, 24)
        return refreshed
            .filter { $0.hasSameOwner(as: item) && !$0.isSystemClone && !$0.isNativeOverflowControl }
            .filter { abs($0.bounds.minX - item.bounds.minX) <= tolerance }
            .min { abs($0.bounds.minX - item.bounds.minX) < abs($1.bounds.minX - item.bounds.minX) }
    }

    static func takeSyntheticClickBudget() -> Bool {
        #if DEBUG
        if let override = syntheticBudgetOverride { return override() }
        #endif
        return SyntheticClickBudgetStore.shared.take()
    }

    nonisolated static func entryTapPostAction(for context: EventContinuationContext) -> () -> Void {
        #if DEBUG
        if let override = entryTapPostOverride { return override }
        if isRunningInTestHost {
            let recorder = onForbiddenLivePost
            return {
                let message = "Forbidden live CGEvent.post reached from test host without entryTapPostOverride"
                if let recorder {
                    recorder(message)
                } else {
                    preconditionFailure(message)
                }
            }
        }
        if let sink = lowLevelPostFallbackSinkForTesting {
            return { sink(context.event, context.sessionLocation) }
        }
        #endif
        return { context.event.post(to: context.sessionLocation) }
    }

    /// Posts a session-level event unconditionally without an event barrier (used to deliver
    /// matching mouse-up releases after mouse-down has already entered macOS).
    nonisolated static func postSessionEvent(_ event: CGEvent) {
        #if DEBUG
        if let override = sessionEventPostOverride {
            override(event)
            return
        }
        if let override = entryTapPostOverride {
            override()
            return
        }
        if isRunningInTestHost {
            reportForbiddenLiveInput("Forbidden live CGEvent.post(.sessionEventTap) reached from test host without post override")
            return
        }
        if let sink = lowLevelPostFallbackSinkForTesting {
            sink(event, .sessionEventTap)
            return
        }
        #endif
        event.post(to: .sessionEventTap)
    }

    nonisolated static var usesLiveEventContinuationCursor: Bool {
        #if DEBUG
        return eventContinuationRunnerOverride == nil && !isRunningInTestHost
        #else
        return true
        #endif
    }

    nonisolated func runEventContinuation(
        context: EventContinuationContext,
        state: EventContinuationState,
        live: () async throws -> Void
    ) async throws {
        #if DEBUG
        if let runner = Self.eventContinuationRunnerOverride {
            try await runner(context, state)
            return
        }
        if Self.isRunningInTestHost {
            let message = "Forbidden live event tap / CGEvent.post reached from test host without eventContinuationRunnerOverride"
            if let recorder = Self.onForbiddenLivePost {
                recorder(message)
                throw EventError.cannotComplete
            }
            preconditionFailure(message)
        }
        #endif
        try await live()
    }

    /// Mutable ownership state for a single `clickConcealedItem` call's temporary reveal and item grant.
    struct OwnedPressRevealState {
        var identifier: String
        var revealToken: UInt64?
        var mintedItemGrantID: UInt64?
        var didComplete = false
        var keptManualReveal = false
    }

    /// Finishes the temporary reveal or preflight grant owned by one `clickConcealedItem` call:
    /// cleans up both reveal and grant on failure; when an in-place open succeeds without a
    /// temporary reveal, an authenticated Touch ID grant keeps its absolute 5-minute window
    /// while any derived (no-prompt) grant ends immediately.
    @MainActor
    func finishOwnedPressReveal(
        _ state: OwnedPressRevealState,
        controller: any MenuBarSectionControlling,
        gate: RevealGate
    ) {
        if !state.didComplete, !state.keptManualReveal {
            cleanUpOwnedPressReveal(
                identifier: state.identifier,
                revealToken: state.revealToken,
                mintedItemGrantID: state.mintedItemGrantID,
                controller: controller,
                gate: gate
            )
        } else if state.revealToken == nil, let grantID = state.mintedItemGrantID {
            let key = SectionLayoutRecord.key(state.identifier)
            if !gate.isAuthenticatedItemGrant(key: key, id: grantID) {
                gate.endItemGrant(key, id: grantID)
            }
        }
    }

    /// Cleanly hands back only the temporary reveal or preflight grant owned by this call.
    @MainActor
    func cleanUpOwnedPressReveal(
        identifier: String,
        revealToken: UInt64?,
        mintedItemGrantID: UInt64?,
        controller: any MenuBarSectionControlling,
        gate: RevealGate
    ) {
        if let token = revealToken {
            controller.endTemporaryItemReveal(identifier, token: token)
        }
        if let grantID = mintedItemGrantID {
            gate.endItemGrant(SectionLayoutRecord.key(identifier), id: grantID)
        }
    }

    /// Pure entry-marker decision invoked synchronously inside `makeEntryEventTap` on the main
    /// run loop right before posting the real CGEvent. Runs `afterPost` synchronously on the
    /// submission path immediately after posting so mouse-up releases never wait on the exit marker.
    @discardableResult
    static nonisolated func handleEntryMarkerPost(
        beforePost: (() -> EventError?)?,
        didPost: OSAllocatedUnfairLock<Bool>,
        countHolder: OSAllocatedUnfairLock<Int>,
        postEvent: () -> Void,
        afterPost: (() -> Void)? = nil,
        onRefused: (EventError) -> Void
    ) -> Bool {
        if let error = beforePost?() {
            onRefused(error)
            return false
        }
        didPost.withLock { $0 = true }
        countHolder.withLock { $0 -= 1 }
        postEvent()
        afterPost?()
        return true
    }

    private static nonisolated func makeMouseDownGate(
        item: MenuBarItem,
        authorization: PressAuthorization,
        verifyIdentity: @escaping @Sendable () -> Bool
    ) -> @Sendable () -> EventError? {
        {
            guard authorization.isStillAuthorized else { return EventError.authorizationRevoked }
            if !verifyIdentity() { return EventError.identityUnverified(item) }
            // Recheck authorization after synchronous in-tap AX reads, immediately before posting.
            guard authorization.isStillAuthorized else { return EventError.authorizationRevoked }
            return nil
        }
    }

    private static nonisolated func makeMouseUpPoster(
        upEvent: CGEvent,
        count: Int,
        upPosted: OSAllocatedUnfairLock<Bool>
    ) -> @Sendable () -> Void {
        let releaseCount = max(1, count)
        return {
            let shouldPost = upPosted.withLock { posted -> Bool in
                guard !posted else { return false }
                posted = true
                return true
            }
            guard shouldPost else { return }
            for _ in 0 ..< releaseCount {
                Self.postSessionEvent(upEvent)
            }
        }
    }

    /// Posts mouse-down gated on `authorization` and required live in-tap container verification
    /// inside `makeEntryEventTap`. Matching mouse-up releases post synchronously on the submission
    /// path right after mouse-down (independent of the exit marker), followed by a bounded routing
    /// settle before `withPointerParked` restores the pointer. A lost acknowledgment after
    /// submission throws `.clickSubmittedAcknowledgmentLost` so callers never retry a sent click.
    func deliverAuthorizedClickEvents(
        _ clickEvents: (down: CGEvent, up: CGEvent),
        to item: MenuBarItem,
        timeout: Duration,
        mouseUpCount: Int,
        authorization: PressAuthorization,
        verifyIdentity: @escaping @Sendable () -> Bool,
        settleAfterMouseUp: (() async -> Void)? = nil
    ) async throws {
        let mouseDownGate = Self.makeMouseDownGate(item: item, authorization: authorization, verifyIdentity: verifyIdentity)
        clickEvents.up.setTargetPID(resolvedPID(for: item))
        let upPosted = OSAllocatedUnfairLock(initialState: false)
        let postMouseUps = Self.makeMouseUpPoster(upEvent: clickEvents.up, count: mouseUpCount, upPosted: upPosted)
        let eventStartTime = ContinuousClock.now
        let downPosted = OSAllocatedUnfairLock(initialState: false)
        var downError: (any Error)?
        do {
            try await postEventWithBarrier(
                clickEvents.down,
                to: item,
                timeout: timeout,
                repeating: 1,
                beforePost: mouseDownGate,
                afterPost: postMouseUps,
                didPost: downPosted
            )
        } catch {
            downError = error
        }
        let didSubmitDown = downPosted.withLock { $0 }
        if didSubmitDown {
            postMouseUps()
            // Keep the cursor parked briefly while Window Server routes the session
            // mouse-ups before withPointerParked restores the user's pointer.
            if let settleAfterMouseUp {
                await settleAfterMouseUp()
            } else {
                await eventSleep(for: .milliseconds(10))
            }
        }
        if !authorization.isStillAuthorized {
            throw EventError.authorizationRevoked
        }
        if let downError {
            throw didSubmitDown ? EventError.clickSubmittedAcknowledgmentLost(item) : downError
        }
        let successDuration = eventStartTime.duration(to: .now)
        updateClickOperationTimeout(successDuration, for: item)
    }
}
