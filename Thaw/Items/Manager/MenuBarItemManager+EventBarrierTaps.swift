//
//  MenuBarItemManager+EventBarrierTaps.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@preconcurrency import CoreGraphics
import MenuBarModel

extension MenuBarItemManager {
    // MARK: Barrier Taps

    private nonisolated func makeMenuBarItemEventTap(
        label: String,
        location: EventTap.Location,
        placement: CGEventTapPlacement,
        context: EventContinuationContext,
        onMatch: @escaping (EventTap) -> Void
    ) -> EventTap {
        EventTap(
            label: label,
            type: context.event.type,
            location: location,
            placement: placement,
            option: .listenOnly
        ) { tap, rEvent in
            guard rEvent.matches(context.event, byIntegerFields: CGEventField.menuBarItemEventFields) else {
                return rEvent
            }
            onMatch(tap)
            // Defensive: Since this EventTap is created with option: .listenOnly,
            // mutating rEvent via setTargetPID is for parity only and will not
            // affect the system event stream.
            rEvent.setTargetPID(context.pid)
            return rEvent
        }
    }

    private nonisolated func makeEntryEventTapCallback(
        context: EventContinuationContext,
        state: EventContinuationState
    ) -> (EventTap, CGEvent) -> CGEvent? {
        { tap, rEvent in
            if rEvent.matches(context.entryEvent, byIntegerFields: [.eventSourceUserData]) {
                Self.handleEntryMarkerPost(
                    beforePost: context.beforePost,
                    didPost: state.didPost,
                    countHolder: state.countHolder,
                    postEvent: Self.entryTapPostAction(for: context),
                    afterPost: context.afterPost,
                    onRefused: { error in
                        tap.disable()
                        state.outcome.settle(.failure(error))
                    }
                )
                return nil
            }
            if rEvent.matches(context.exitEvent, byIntegerFields: [.eventSourceUserData]) {
                tap.disable()
                state.outcome.settle(.success(()))
                return nil
            }
            return rEvent
        }
    }

    /// The tap on the owner's queue, which watches for the two marker events
    /// and swallows both so the owner never sees them.
    ///
    /// The entry marker arriving means the owner has drained everything ahead
    /// of it, which is the moment the real event can go out. The exit marker
    /// arriving means the run is over.
    nonisolated func makeEntryEventTap(
        context: EventContinuationContext,
        state: EventContinuationState
    ) -> EventTap {
        EventTap(
            label: "EventTap 1",
            type: .null,
            location: context.ownerLocation,
            placement: .headInsertEventTap,
            option: .defaultTap,
            callback: makeEntryEventTapCallback(context: context, state: state)
        )
    }

    #if DEBUG
    /// Builds an inert entry-marker tap with the exact production callback wiring without
    /// opening a Core Graphics Mach port or consuming a tap-pool slot (Sol S1).
    nonisolated func makeInertEntryEventTapForTesting(
        context: EventContinuationContext,
        state: EventContinuationState
    ) -> EventTap {
        EventTap(
            label: "EventTap 1 (inert test)",
            types: [.null],
            location: .sessionEventTap,
            placement: .headInsertEventTap,
            option: .listenOnly,
            opensPort: false,
            callback: makeEntryEventTapCallback(context: context, state: state)
        )
    }
    #endif

    /// The listener on the session tap, which sees the real event come back
    /// around and decides whether to go another round or close the run out.
    private nonisolated func makeSessionEventTap(
        context: EventContinuationContext,
        state: EventContinuationState
    ) -> EventTap {
        makeMenuBarItemEventTap(
            label: "EventTap 2",
            location: context.sessionLocation,
            placement: .tailAppendEventTap,
            context: context
        ) { tap in
            if state.countHolder.withLock({ $0 }) <= 0 {
                tap.disable()
                context.exitEvent.post(to: context.ownerLocation)
            } else {
                context.entryEvent.post(to: context.ownerLocation)
            }
        }
    }

    nonisolated func makeContinuationEventTaps(
        context: EventContinuationContext,
        state: EventContinuationState
    ) -> [EventTap] {
        [
            makeEntryEventTap(
                context: context,
                state: state
            ),
            makeSessionEventTap(
                context: context,
                state: state
            ),
        ]
    }
}
