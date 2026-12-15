//
//  MenuBarItemAXProvider+ChevronSweep.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarModel
import os.lock
import ThawAXCore

/// The chevron hit-test sweep and what it remembers between walks. MB-SB-011: what a sweep remembers is the evidence of one
/// generation. An invalidation (a display change, an engine reset) starts a new one: every sighting and absence recorded
/// before it is forgotten, and a sweep that began before it records nothing when it ends, so no answer after the invalidation
/// rests on a sweep made before it (`invalidateChevronSweeps`).
nonisolated extension MenuBarItemAXProvider {
    private static let sweepLog = DiagLog(category: "MenuBarItemAXProvider")

    /// What the last hit-test sweep on a display learned, so the next one can
    /// be cheaper.
    private struct ChevronProbeMemo {
        /// Where a chevron was last seen, or nil when the last full sweep
        /// found none.
        var hint: CGRect?

        /// When the last full sweep came back empty. Only meaningful while
        /// hint is nil.
        var lastAbsentAt: ContinuousClock.Instant?
    }

    /// The memos of one generation: the count of invalidations so far, and what the sweeps since the last one learned.
    private struct ChevronSweepState {
        var generation = 0
        var memos = [CGDirectDisplayID: ChevronProbeMemo]()
    }

    /// Reached from a detached task, so the memo needs its own lock rather
    /// than actor isolation.
    private static let chevronSweeps = OSAllocatedUnfairLock(initialState: ChevronSweepState())

    /// The number of invalidations so far. A walk takes it before it starts and its memo is stamped with it: a memo from an
    /// earlier generation answers nothing (`nativeOverflowMemo`).
    static var currentChevronGeneration: Int {
        chevronSweeps.withLock { $0.generation }
    }

    /// An invalidation (`NativeOverflowPresence.noteInvalidation`): every recorded sighting and absence is forgotten, and a sweep
    /// that began earlier records nothing when it ends, even where the same display ID is back.
    static func invalidateChevronSweeps() {
        chevronSweeps.withLock {
            $0.generation &+= 1
            $0.memos.removeAll()
        }
    }

    /// The memoized walk of this generation that is still fresh, or nil (`nativeOverflowObservation`'s one reuse rule).
    static func reusableObservation(on display: CGDirectDisplayID, at now: ContinuousClock.Instant, generation: Int) -> NativeOverflowReading? {
        overflowObservationMemo.withLock { $0[display] }.flatMap {
            now - $0.readAt < overflowObservationLifetime && $0.generation == generation ? $0.observation : nil
        }
    }

    /// Memoizes a walk that began at `readAt` in `generation`; a walk an invalidation overtook is stored with its own
    /// generation, so `nativeOverflowMemo` and `reusableObservation` refuse it.
    static func recordObservation(_ observation: NativeOverflowReading, on display: CGDirectDisplayID, readAt: ContinuousClock.Instant, generation: Int) {
        overflowObservationMemo.withLock {
            $0[display] = OverflowObservationMemo(observation: observation, readAt: readAt, generation: generation)
        }
    }

    /// How long an empty sweep is trusted; longer than the 5 s refresh backstop, or the hit-tests run every refresh.
    /// A built-in display runs out of room sooner than an external one, so it is swept more often.
    static nonisolated func chevronAbsenceCooldown(isBuiltIn: Bool) -> Duration {
        isBuiltIn ? .seconds(12) : .seconds(60)
    }

    /// The chevron hit-test, narrowed by what the last sweep of this generation found.
    ///
    /// A full sweep is about 128 AX hit-tests; the chevron reappears at nearly
    /// the same x, so a narrow band answers first and a miss falls back.
    ///
    /// Returns .unavailable only when a sweep ran out of budget, or a walk an invalidation overtook (`generation` is not the
    /// current one); a partial sweep must never claim .absent. `masked` and `probe` are the seams a test gives: whether Thaw owns
    /// the menu bar, and the hit-test itself.
    static func chevronObservationByHitTest(
        on display: CGDirectDisplayID,
        displayBounds: CGRect,
        walkRulesOut: Bool,
        generation: Int,
        masked: Bool? = nil,
        probe: any MenuBarChevronProbing = MenuBarChevronProbeProvider.current
    ) -> NativeOverflowReading {
        let (current, memo) = chevronSweeps.withLock { ($0.generation, $0.memos[display] ?? ChevronProbeMemo()) }
        // A walk hands over the generation it began in, with the display geometry it read then. One an invalidation has overtaken
        // holds geometry from before it: it sweeps nothing, so no strip of the old arrangement is read into the new generation.
        guard generation == current else { return .unavailable }
        let cooldown = chevronAbsenceCooldown(isBuiltIn: CGDisplayIsBuiltin(display) != 0)

        // While Thaw's own menus are in the bar, hold the last observation:
        // AppKit answers those hits on this thread and NSMenu asserts off the main one.
        let masked = masked ?? isThawTheMenuBarOwner(NSWorkspace.shared.menuBarOwningApplication?.processIdentifier)
        noteMaskedSkip(on: display, skipping: masked && memo.hint == nil && memo.lastAbsentAt == nil && !walkRulesOut)
        if masked {
            return Self.chevronObservationWhileMasked(
                hint: memo.hint,
                lastAbsentAt: memo.lastAbsentAt,
                now: .now,
                cooldown: cooldown,
                walkRulesOutChevron: walkRulesOut
            )
        }

        if let hint = memo.hint {
            switch probe.readOverflowChevrons(in: narrowedProbeRect(around: hint, in: displayBounds)) {
            case let .present(frames):
                recordChevronSweep(found: frames.first, on: display, generation: generation)
                return .present(frames)
            case .unavailable:
                // The band gave up: keep the hint and don't widen on a slow bar.
                return .unavailable
            case .absent:
                break
            }
        } else if let lastAbsentAt = memo.lastAbsentAt,
                  ContinuousClock.now - lastAbsentAt < cooldown
        {
            return .absent
        }

        let full = probe.readOverflowChevrons(in: displayBounds)
        switch full {
        case let .present(frames):
            recordChevronSweep(found: frames.first, on: display, generation: generation)
        case .absent:
            recordChevronSweep(found: nil, on: display, generation: generation)
        case .unavailable:
            // Not recorded: an unfinished sweep must not start the 12 s cooldown.
            break
        }
        return full
    }

    static nonisolated func isThawTheMenuBarOwner(_ owner: pid_t?) -> Bool {
        owner.map(AXPrimitives.isOwnProcess) ?? false
    }

    /// The band to sweep around a previous sighting.
    ///
    /// Only the horizontal span may shrink: detectChevrons probes at the rect's
    /// minY and rejects hits centred outside it.
    private static func narrowedProbeRect(around hint: CGRect, in displayBounds: CGRect) -> CGRect {
        let padding: CGFloat = 60
        let minX = max(displayBounds.minX, hint.minX - padding)
        let maxX = min(displayBounds.maxX, hint.maxX + padding)
        guard maxX > minX else {
            return displayBounds
        }
        return CGRect(
            x: minX,
            y: displayBounds.minY,
            width: maxX - minX,
            height: displayBounds.height
        )
    }

    /// Records what a sweep of `generation` found. A sweep that an invalidation overtook records nothing.
    private static func recordChevronSweep(found frame: CGRect?, on display: CGDirectDisplayID, generation: Int) {
        let recorded = chevronSweeps.withLock { state -> (isCurrent: Bool, previous: ChevronProbeMemo?) in
            guard state.generation == generation else { return (false, nil) }
            let previous = state.memos[display]
            if let frame {
                state.memos[display] = ChevronProbeMemo(hint: frame, lastAbsentAt: nil)
            } else {
                state.memos[display] = ChevronProbeMemo(hint: nil, lastAbsentAt: .now)
            }
            return (true, previous)
        }
        guard recorded.isCurrent else { return }
        let previous = recorded.previous
        // Logged on transitions only: the probe runs up to four times a second,
        // and only the edge a chevron was lost or found on matters.
        if previous?.hint != nil, frame == nil {
            sweepLog.notice(
                "chevron: a full sweep found none on display \(Int(display)) after a sighting; the arrows may be back"
            )
        } else if previous?.hint == nil, let frame {
            sweepLog.info(
                "chevron: found at \(Int(frame.origin.x)), \(Int(frame.origin.y)), \(Int(frame.width)) x \(Int(frame.height)) on display \(Int(display))"
            )
        }
    }
}
