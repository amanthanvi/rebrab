//
//  MenuBarItemManager+EventHelpers.swift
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
import os.lock
import ThawConcurrency

// MARK: - Event Helpers

extension MenuBarItemManager {
    /// Something went wrong while driving a menu bar item with synthetic events.
    ///
    /// The cases split along one line that matters downstream: a few of them
    /// mean the item's owner was handed events and stayed silent, and the rest
    /// mean Thaw never got as far as asking. See indicatesUnresponsiveOwner.
    enum EventError: CustomStringConvertible, LocalizedError {
        /// Nothing more specific is known.
        case cannotComplete
        /// No event source could be obtained to post through.
        case invalidEventSource
        /// The pointer's location could not be read.
        case missingMouseLocation
        /// Core Graphics refused to build one of the events.
        case eventCreationFailure(MenuBarItem)
        /// The owner never acknowledged an event within the allotted time.
        case eventOperationTimeout(MenuBarItem)
        /// The item is one the window server will not let Thaw rearrange.
        ///
        /// Carries why when the refusal came from an orderability check;
        /// nil where the error is raised on a path that has no reason in
        /// hand. See MenuBarItem.orderabilityRefusal(experimentalSystemItemHiding:).
        case itemNotMovable(MenuBarItem, MenuBarItem.OrderabilityRefusal?)
        /// The item took longer to react than the caller was willing to wait.
        case itemResponseTimeout(MenuBarItem)
        /// The item's on-screen rectangle could not be resolved.
        case missingItemBounds(MenuBarItem)
        /// Every anchor the move was planned against, the primary one and the
        /// alternates recorded beside it at drop time, disappeared between
        /// planning and execution. The bar moved under us; nothing has been
        /// learned about the item itself, so this case is deliberately
        /// environmental and catch sites must not write a persisted verdict
        /// from it.
        case destinationAnchorLost(MenuBarItem)
        /// Reveal, deputy, Zen, or termination authorization ended before the
        /// synthetic mouse-down event was submitted to macOS.
        case authorizationRevoked
        /// Positive item identity could not be verified on the fresh read.
        case identityUnverified(MenuBarItem)
        /// A synthetic click was submitted to macOS (with matching releases posted on the
        /// submission path), then its barrier acknowledgment failed or timed out; callers
        /// must never retry a submitted click.
        case clickSubmittedAcknowledgmentLost(MenuBarItem)

        /// Everything a case has to be able to say about itself: a token for
        /// logs, a sentence for the user, the item it happened to, and, for
        /// the one case that subdivides, which refusal it was.
        ///
        /// Answering all of these from one switch keeps them from drifting
        /// apart as cases come and go.
        private var report: (token: String, sentence: String, item: MenuBarItem?, reason: String?) {
            switch self {
            case .cannotComplete:
                return ("cannotComplete", "The operation did not run to completion", nil, nil)
            case .invalidEventSource:
                return ("invalidEventSource", "No usable event source", nil, nil)
            case .missingMouseLocation:
                return ("missingMouseLocation", "The pointer's location is unavailable", nil, nil)
            case let .eventCreationFailure(item):
                return ("eventCreationFailure", "No event could be built for “\(item.displayName)”", item, nil)
            case let .eventOperationTimeout(item):
                return ("eventOperationTimeout", "Posting events to “\(item.displayName)” ran out of time", item, nil)
            case let .itemNotMovable(item, refusal):
                let sentence = switch refusal {
                case .hiddenControlItem:
                    String(localized: "“\(item.displayName)” is one of Rebrab’s own control items and cannot be moved")
                case .systemAnchored where item.tag.isPinnedControlCenterControl:
                    String(localized: "“\(item.displayName)” is a Control Center control, so macOS places it and Rebrab cannot. Hold ⌘ and drag it in the menu bar to move it")
                case .systemAnchored:
                    String(localized: "“\(item.displayName)” is anchored by macOS and cannot be moved")
                case .requiresExperimentalHiding:
                    String(localized: "“\(item.displayName)” can’t be moved until “Allow hiding macOS system items” is turned on in Layout settings")
                case .notAgentManaged:
                    String(localized: "“\(item.displayName)” is placed by macOS itself and cannot be moved")
                case .nativeOverflowControl:
                    String(localized: "“\(item.displayName)” is macOS’s overflow arrow, not a menu bar item, and cannot be moved")
                case nil:
                    "“\(item.displayName)” cannot be moved"
                }
                return (
                    "itemNotMovable",
                    sentence,
                    item,
                    refusal.map { String(describing: $0) }
                )
            case let .itemResponseTimeout(item):
                return ("itemResponseTimeout", "“\(item.displayName)” never answered", item, nil)
            case let .missingItemBounds(item):
                return ("missingItemBounds", "“\(item.displayName)” has no known bounds", item, nil)
            case let .destinationAnchorLost(item):
                return (
                    "destinationAnchorLost",
                    String(localized: "“\(item.displayName)” could not be placed. The items it was dropped beside have disappeared"),
                    item,
                    nil
                )
            case .authorizationRevoked:
                return ("authorizationRevoked", "Press authorization ended before submission", nil, nil)
            case let .identityUnverified(item):
                return ("identityUnverified", "Could not verify item identity for “\(item.displayName)”", item, nil)
            case let .clickSubmittedAcknowledgmentLost(item):
                return ("clickSubmittedAcknowledgmentLost", "Click was submitted to “\(item.displayName)” but acknowledgment was lost", item, nil)
            }
        }

        var description: String {
            let form = report
            guard let item = form.item else {
                return "\(Self.self).\(form.token)"
            }
            // The refusal token stays part of this line so existing log-diffing
            // and saved searches on itemNotMovable keep matching; the reason
            // rides along instead of replacing it.
            let reason = form.reason.map { ", reason: \($0)" } ?? ""
            return "\(Self.self).\(form.token)(item: \(item.tag)\(reason))"
        }

        var errorDescription: String? {
            report.sentence
        }

        /// Whether this failure means the item's owner never acknowledged
        /// the events we posted.
        ///
        /// Only failures that are specifically about the owner staying
        /// silent count. cannotComplete is deliberately excluded: it is
        /// the catch-all, and attributing it to the owner would mark items
        /// over failures that had nothing to do with them.
        var indicatesUnresponsiveOwner: Bool {
            switch self {
            case .eventOperationTimeout, .itemResponseTimeout, .clickSubmittedAcknowledgmentLost:
                true
            case .cannotComplete, .invalidEventSource, .missingMouseLocation,
                 .eventCreationFailure, .itemNotMovable, .missingItemBounds,
                 .destinationAnchorLost, .authorizationRevoked, .identityUnverified:
                false
            }
        }

        var recoverySuggestion: String? {
            guard case let .itemNotMovable(_, refusal) = self else {
                return "Try again. If this keeps happening, please file a bug report."
            }
            // Any other refusal means the system pinned the item, so a retry changes nothing. Settings can lift this one, but
            // the suggestion doesn't promise the move: the assertion path behind the gate is experimental.
            guard refusal == .requiresExperimentalHiding else { return nil }
            return String(localized: "Turning on “Allow hiding macOS system items” in Layout settings may let this item move; macOS may still refuse it.")
        }
    }

    // MARK: Waiting

    /// The input-idle window a synthetic cursor move requires. Configurable
    /// escape hatch ported from the Thaw 2 move path (there
    /// inputPauseThresholdMs, default 50 ms): users hit by cursor kidnapping
    /// during reordering can widen it via
    /// defaults write <bundle-id> InputPauseThresholdMs -int <milliseconds>.
    static nonisolated var inputPauseThreshold: Duration {
        Duration.milliseconds(max(
            0,
            Defaults.integer(forKey: .inputPauseThresholdMs)
        ))
    }

    /// Whether the user's hands have been off the pointer for at least
    /// duration.
    ///
    /// A held modifier, a held button, a recent move, and a recent scroll all
    /// count as the user still driving. Synthetic events posted on top of real
    /// input get interleaved with it, so callers wait for all four to go quiet.
    ///
    /// - Parameter duration: How far back the movement and scroll history has
    ///   to be clear.
    nonisolated func hasUserPausedInput(for duration: Duration) -> Bool {
        guard NSEvent.modifierFlags.isEmpty, !MouseHelpers.isButtonPressed() else {
            return false
        }
        return !MouseHelpers.lastMovementOccurred(within: duration) &&
            !MouseHelpers.lastScrollWheelOccurred(within: duration)
    }

    /// Waits until the user stops touching the pointer, with no bound.
    ///
    /// - Throws: EventError.cannotComplete when the calling task is cancelled.
    nonisolated func waitForUserToPauseInput() async throws {
        guard await waitForUserToPauseInput(timeout: nil) else {
            throw EventError.cannotComplete
        }
    }

    /// Waits until the user stops touching the pointer, polling every 20 ms.
    /// A bound lets an edit the user is waiting on proceed past a hand that never stops moving.
    ///
    /// - Parameter timeout: How long to wait for the pause before giving up;
    ///   nil waits unboundedly (cancellation ends the wait).
    /// - Returns: Whether the user actually paused within the bound; false
    ///   when the calling task is cancelled.
    nonisolated func waitForUserToPauseInput(timeout: Duration?) async -> Bool {
        let deadline = timeout.map { ContinuousClock.now + $0 }
        while !Task.isCancelled {
            if hasUserPausedInput(for: Self.inputPauseThreshold) {
                return true
            }
            if let deadline, ContinuousClock.now >= deadline {
                return false
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// Holds off until at least 25 ms have elapsed since the last move, and returns whether it waited.
    ///
    /// Moves that land back-to-back race the window server's own bookkeeping,
    /// so a move arriving inside that gap waits out whatever is left of it. The
    /// first move of a session, and any move that is already late enough, waits
    /// for nothing.
    @discardableResult
    nonisolated func waitForMoveOperationBuffer() async throws -> Bool {
        guard let lastMove = await moveActivity.lastInstant else { return false }
        let remaining = max(.milliseconds(25) - lastMove.duration(to: .now), .zero)
        guard remaining > .zero else { return false }
        MenuBarItemManager.diagLog.debug("Holding \(remaining) before the next move operation")
        do { try await Task.sleep(for: remaining); return true } catch { throw EventError.cannotComplete }
    }

    /// Pauses for duration, out of reach of cancellation.
    ///
    /// The gaps between posted events are part of the sequence the window
    /// server is being walked through. Dropping one because the surrounding
    /// task was cancelled would leave that sequence half-finished, so the sleep
    /// runs in a task of its own, which does not inherit the cancellation.
    nonisolated func eventSleep(for duration: Duration = .milliseconds(25)) async {
        let sleeper = Task {
            try? await Task.sleep(for: duration)
        }
        await sleeper.value
    }

    // MARK: Item Geometry
    // Move-guard bounds, strict positive-identity pressBounds, and entry-marker gate live in
    // MenuBarItemManager+PressBounds.swift.

    // MARK: Event Plumbing

    /// Where the pointer is right now, in Core Graphics coordinates.
    ///
    /// Callers stash this before warping the cursor onto an item so they can
    /// put it back where the user left it.
    nonisolated func getMouseLocation() throws -> CGPoint {
        guard let location = MouseHelpers.locationCoreGraphics else {
            throw EventError.missingMouseLocation
        }
        return location
    }

    /// The process that actually vends item, and therefore the one that
    /// events and Accessibility queries have to be addressed to.
    ///
    /// Items handed over by a host process report an owner that is not the
    /// process listening for them, so a known source PID wins, then the owner.
    /// An item listed with neither is found by bundle ID; see ItemOwnerLookup.
    nonisolated func resolvedPID(for item: MenuBarItem) -> pid_t {
        ItemOwnerLookup.pid(for: item)
    }

    /// The event source for stateID, built once and then reused.
    ///
    /// Suppression settings live on the source rather than on the events posted
    /// through it, so rebuilding a source per event would silently discard what
    /// stopSuppressingLocalEvents() configured. The cache is read and
    /// written under separate lock acquisitions on purpose: CGEventSource is
    /// a system call and is not made while holding the lock.
    nonisolated func getEventSource(
        with stateID: CGEventSourceStateID = .hidSystemState
    ) throws -> CGEventSource {
        enum Context {
            static let cache = OSAllocatedUnfairLock(initialState: [CGEventSourceStateID: CGEventSource]())
        }
        if let source = Context.cache.withLock({ $0[stateID] }) {
            return source
        }
        guard let source = CGEventSource(stateID: stateID) else {
            throw EventError.invalidEventSource
        }
        Context.cache.withLock { $0[stateID] = source }
        return source
    }

    /// Clears the filters that would otherwise swallow local events while
    /// Thaw's own events are in flight.
    ///
    /// Posting a synthetic event puts the session into a suppression state, and
    /// by default that state drops the very events being posted. Both states
    /// that can apply here are opened up, and the interval that would keep them
    /// suppressed afterwards is zeroed.
    nonisolated func stopSuppressingLocalEvents() throws {
        let source = try getEventSource(with: .combinedSessionState)
        let suppressionStates: [CGEventSuppressionState] = [
            .eventSuppressionStateRemoteMouseDrag,
            .eventSuppressionStateSuppressionInterval,
        ]
        for state in suppressionStates {
            source.setLocalEventsFilterDuringSuppressionState(.permitAllEvents, state: state)
        }
        source.localEventsSuppressionInterval = 0
    }

    // MARK: Continuation Boxes

    /// The unchanging half of a barrier run: the event being delivered, the
    /// marker events that bracket it, and the two places they are posted to.
    nonisolated struct EventContinuationContext: @unchecked Sendable {
        let event: CGEvent
        let pid: pid_t
        let entryEvent: CGEvent
        let exitEvent: CGEvent
        /// The item owner's own event queue, where the markers are posted.
        let ownerLocation: EventTap.Location
        /// The session tap, where the real event is posted and observed.
        let sessionLocation: EventTap.Location
        /// Optional main-run-loop gate checked right before posting the real event (mouse-down only).
        let beforePost: (@Sendable () -> EventError?)?
        /// Optional hook invoked on the submission path immediately after posting the real event,
        /// independent of the exit marker (used to post matching mouse-up releases right away).
        let afterPost: (@Sendable () -> Void)?
    }

    /// The mutable half, shared between the taps, the inner task, and the
    /// cancellation handler.
    ///
    /// outcome settles the run exactly once, whichever of the exit marker or
    /// a cancellation gets there first. A cancellation that arrives before the
    /// body has registered its continuation is kept and delivered on
    /// registration, so it can never be dropped and leave the run waiting.
    nonisolated struct EventContinuationState: Sendable {
        let countHolder: OSAllocatedUnfairLock<Int>
        let didPost: OSAllocatedUnfairLock<Bool>
        let outcome: OneShotContinuation<Void, any Error>
        let innerTaskHolder: OSAllocatedUnfairLock<Task<Void, Never>?>
    }

    private nonisolated func makeContinuationTask(
        eventTaps: [EventTap],
        entryEvent: CGEvent,
        ownerLocation: EventTap.Location
    ) -> Task<Void, Never> {
        Task {
            for eventTap in eventTaps {
                eventTap.enable()
            }
            entryEvent.post(to: ownerLocation)
        }
    }

    // MARK: Barrier Taps
    // Tap builders live in MenuBarItemManager+EventBarrierTaps.swift.

    private nonisolated func awaitEventContinuation(
        context: EventContinuationContext,
        state: EventContinuationState,
        eventTaps: inout [EventTap]
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            state.outcome.setContinuation(continuation)

            let continuationEventTaps = makeContinuationEventTaps(
                context: context,
                state: state
            )
            eventTaps.append(contentsOf: continuationEventTaps)

            let innerTask = makeContinuationTask(
                eventTaps: continuationEventTaps,
                entryEvent: context.entryEvent,
                ownerLocation: context.ownerLocation
            )
            state.innerTaskHolder.withLock { $0 = innerTask }
            if Task.isCancelled {
                innerTask.cancel()
            }
        }
    }

    /// Runs the continuation and invalidates its event taps afterwards. Cancelling it cancels the inner task.
    private nonisolated func awaitCancellableEventContinuation(context: EventContinuationContext, state: EventContinuationState) async throws {
        var eventTaps = [EventTap]()
        defer { eventTaps.forEach { $0.invalidate() } }
        try await withTaskCancellationHandler {
            try await awaitEventContinuation(context: context, state: state, eventTaps: &eventTaps)
        } onCancel: {
            state.innerTaskHolder.withLock { $0 }?.cancel()
            // Settle here too: cancelling an inner task that already finished wakes nobody.
            state.outcome.settle(.failure(CancellationError()))
        }
    }

    // MARK: Barrier Operation

    /// Assembles everything a barrier run needs before any tap exists: the two
    /// marker events, the two locations they travel between, and the boxes the
    /// taps use to talk back to the continuation.
    ///
    /// event is stamped with its destination process here so that the taps
    /// are built against an event already in its final form.
    nonisolated func prepareEventContinuation(
        for event: CGEvent,
        item: MenuBarItem,
        repeating count: Int,
        beforePost: (@Sendable () -> EventError?)?,
        afterPost: (@Sendable () -> Void)? = nil,
        didPost: OSAllocatedUnfairLock<Bool>
    ) throws -> (context: EventContinuationContext, state: EventContinuationState) {
        guard
            let entryEvent = CGEvent.uniqueNullEvent(),
            let exitEvent = CGEvent.uniqueNullEvent()
        else {
            throw EventError.eventCreationFailure(item)
        }

        let pid = resolvedPID(for: item)
        event.setTargetPID(pid)

        let context = EventContinuationContext(
            event: event,
            pid: pid,
            entryEvent: entryEvent,
            exitEvent: exitEvent,
            ownerLocation: .pid(pid),
            sessionLocation: .sessionEventTap,
            beforePost: beforePost,
            afterPost: afterPost
        )
        let state = EventContinuationState(
            countHolder: OSAllocatedUnfairLock(initialState: count),
            didPost: didPost,
            outcome: OneShotContinuation<Void, any Error>(),
            innerTaskHolder: OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        )
        return (context, state)
    }

    /// Runs one barrier: post the event, wait for the owner to acknowledge it,
    /// and tear the taps down whichever way the run ends.
    private nonisolated func performEventContinuationOperation(
        event: CGEvent,
        item: MenuBarItem,
        timeout: Duration,
        repeating count: Int,
        beforePost: (@Sendable () -> EventError?)?,
        afterPost: (@Sendable () -> Void)?,
        didPost: OSAllocatedUnfairLock<Bool>
    ) async throws {
        let shouldHideCursor = Self.usesLiveEventContinuationCursor
        if shouldHideCursor { MouseHelpers.hideCursor() }
        defer { if shouldHideCursor { MouseHelpers.showCursor() } }

        let (context, state) = try prepareEventContinuation(
            for: event,
            item: item,
            repeating: count,
            beforePost: beforePost,
            afterPost: afterPost,
            didPost: didPost
        )
        let timeoutTask = Task {
            try await Task<Void, any Error>.withTimeout(timeout * count) {
                try await self.runEventContinuation(context: context, state: state) {
                    try await self.awaitCancellableEventContinuation(context: context, state: state)
                }
            }
        }

        do {
            try await timeoutTask.value
        } catch is TaskTimeoutError {
            throw EventError.eventOperationTimeout(item)
        } catch let error as EventError {
            throw error
        } catch {
            throw EventError.cannotComplete
        }
    }

    /// Posts an event to the given menu bar item and waits until
    /// it is received before returning.
    ///
    /// - Parameters:
    ///   - event: The event to post.
    ///   - item: The menu bar item that the event targets.
    ///   - timeout: The base duration to wait before throwing an error.
    ///     The value of this parameter is multiplied by count to
    ///     produce the actual timeout duration.
    ///   - count: The number of times to repeat the operation. As it
    ///     is considerably more efficient, prefer increasing this value
    ///     over repeatedly calling postEventWithBarrier.
    ///   - beforePost: Optional main-run-loop gate evaluated inside `makeEntryEventTap` right before posting.
    ///   - didPost: Optional flag set to `true` once `event.post` actually runs.
    nonisolated func postEventWithBarrier(
        _ event: CGEvent,
        to item: MenuBarItem,
        timeout: Duration,
        repeating count: Int = 1,
        beforePost: (@Sendable () -> EventError?)? = nil,
        afterPost: (@Sendable () -> Void)? = nil,
        didPost: OSAllocatedUnfairLock<Bool>? = nil
    ) async throws {
        try await performEventContinuationOperation(
            event: event,
            item: item,
            timeout: timeout,
            repeating: count,
            beforePost: beforePost,
            afterPost: afterPost,
            didPost: didPost ?? OSAllocatedUnfairLock(initialState: false)
        )
    }
}
