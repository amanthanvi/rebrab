//
//  DriftCorrection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// Drift correction's decisions (ADR 0014, Mechanism: Drift correction), as pure functions. DriftCorrector runs them.
///
/// The bar drifted when the drawn Visible items, read off the bar by leading edge, stood in the user's recorded
/// order at one look and stand in another at the next, with nothing Rebrab or the user did to explain it: something
/// outside Rebrab's plan moved them. Only a change away from an agreeing bar counts. A bar that already disagrees
/// with the record (a layout saved before this, a ⌘-drag the record didn't take) is left alone, so drift correction
/// never imposes an old order.
///
/// Order is compared by canonical identifier alone, among items both orders hold, so an item that grew or shrank,
/// or one macOS pushed into its overflow, is never drift.
nonisolated enum DriftCorrection {
    /// How long the bar must stay drifted before the correction writes.
    static let debounce = Duration.milliseconds(1500)
    /// How often a quiet bar is read for an order-only change, which changes no window and no item set.
    static let interval = Duration.seconds(10)

    /// The recorded items the drawn order has out of place: the fewest that, moved, restore the recorded order
    /// (every common item outside one longest run already in recorded order). Nil when nothing drifted.
    static func misplaced(recorded: [String], drawn: [String]) -> Set<String>? {
        var rank: [String: Int] = [:]
        for (index, identifier) in recorded.map(SectionLayoutRecord.key).enumerated() where rank[identifier] == nil {
            rank[identifier] = index
        }
        var seen = Set<String>()
        let common = drawn.map(SectionLayoutRecord.key).filter { rank[$0] != nil && seen.insert($0).inserted }
        guard common.count > 1 else { return nil }
        let kept = longestRun(common.map { rank[$0] ?? 0 })
        let misplaced = Set(common.enumerated().filter { !kept.contains($0.offset) }.map(\.element))
        return misplaced.isEmpty ? nil : misplaced
    }

    /// The positions of one longest strictly increasing run of values (patience sorting).
    static func longestRun(_ values: [Int]) -> Set<Int> {
        var tails: [Int] = []
        var tailIndex: [Int] = []
        var previous = Array(repeating: -1, count: values.count)
        for (index, value) in values.enumerated() {
            var low = 0, high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if tails[mid] < value { low = mid + 1 } else { high = mid }
            }
            if low > 0 { previous[index] = tailIndex[low - 1] }
            if low == tails.count {
                tails.append(value)
                tailIndex.append(index)
            } else {
                tails[low] = value
                tailIndex[low] = index
            }
        }
        var run = Set<Int>()
        var cursor = tailIndex.last ?? -1
        while cursor >= 0 {
            run.insert(cursor)
            cursor = previous[cursor]
        }
        return run
    }

    /// What has to hold for drift correction to look at the bar or write, read again after every wait.
    struct Eligibility: Equatable {
        var isRevealed = false
        var isUserDragging = false
        /// A ⌘-drag ended after the saved order last caught up with the bar (SavedOrderMirrorGate.mirrorIsBehind).
        var dragNotYetMirrored = false
        /// A Layout edit, a profile apply or hold, a layout reset, or a move Rebrab made just now.
        var editOrMoveInFlight = false
        var isSettling = false
        var arrangementIsManual = false
        /// The table is granted and writable, Rebrab isn't stood down, and MenuBarAgent honours the table.
        var canWriteTable = true
        var isScreenLocked = false
        /// IdleGate closed: every display asleep, or the session inactive (a fast user switch).
        var idleWorkPaused = false
        /// A MenuBarAgent restart is being handled: the assertion, the apply and the cache pass aren't done.
        var agentRestarting = false
        /// macOS has the main bar slid away (auto-hide): a read lists nothing and the store skips the write
        /// (HiddenBarGate), so the corrector doesn't look, take the lane or ask for work.
        var barHidden = false

        var allowsCorrection: Bool {
            !isRevealed && !isUserDragging && !dragNotYetMirrored && !editOrMoveInFlight && !isSettling
                && !arrangementIsManual && canWriteTable && !isScreenLocked && !idleWorkPaused && !agentRestarting && !barHidden
        }
    }

    /// The last look that found the recorded items in the recorded order: the whole bar as it was then (Look).
    /// Drift is only ever a change among the items of that look, and which of them moved is read against it, so an
    /// item that wasn't there, or the whole bar when it never agreed, is left as it is. A look counts only when at
    /// least two recorded items are drawn; one that doesn't, or a closed gate, forgets it, so the bar must be seen
    /// agreeing again before a change from it is taken for drift.
    struct Baseline: Equatable {
        static let minimumDrawn = 2

        private(set) var look: Look?

        /// The recorded items seen agreeing.
        var agreeing: Set<String>? {
            look.map { Set($0.members) }
        }

        var hasAgreed: Bool {
            look != nil
        }

        /// Takes a look at the bar and returns the items to correct: when the recorded items seen agreeing no longer
        /// stand in the recorded order, the items that moved since the agreeing look (moved(from:to:)).
        mutating func observe(_ now: Look, recorded: [String]) -> Set<String>? {
            guard now.members.count >= Self.minimumDrawn else {
                look = nil
                return nil
            }
            var drifted: Set<String>?
            if let base = look {
                let known = Set(base.members)
                if DriftCorrection.misplaced(recorded: recorded, drawn: now.members.filter(known.contains)) != nil {
                    drifted = DriftCorrection.moved(from: base, to: now)
                }
            }
            if DriftCorrection.misplaced(recorded: recorded, drawn: now.members) == nil {
                look = now
            }
            return drifted
        }

        /// A look of the recorded items alone, with no table values.
        mutating func observe(order: [String], recorded: [String]) -> Set<String>? {
            observe(Look(sequence: order, members: order, values: [:]), recorded: recorded)
        }

        mutating func forget() {
            look = nil
        }
    }

    /// The order table as a rank order: its keys sorted by value. MenuBarAgent renumbering the values while keeping
    /// their order leaves it unchanged, so only a real move makes the corrector walk the bar.
    static func ranks(of table: [String: Double]) -> [String] {
        table.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }.map(\.key)
    }

    /// Gives up on drift the bar keeps coming back to: an item corrected `maximumAttempts` times within `window` is
    /// let stand, and so is a correction that includes it, so two writers never fight. Counted per item, so items
    /// that take turns reach the limit too, and only for corrections that wrote. Kept in memory: a relaunch allows
    /// three more tries, still within AutomaticWriteBudget.
    struct Attempts: Equatable {
        static let maximumAttempts = 3
        static let window = Duration.seconds(10 * 60)

        private var times: [String: [ContinuousClock.Instant]] = [:]

        /// Whether a correction of these items may run now.
        mutating func allows(_ items: Set<String>, at now: ContinuousClock.Instant) -> Bool {
            for key in times.keys {
                times[key]?.removeAll { $0.duration(to: now) >= Self.window }
            }
            return items.allSatisfy { (times[$0]?.count ?? 0) < Self.maximumAttempts }
        }

        /// Counts a correction of these items that wrote.
        mutating func record(_ items: Set<String>, at now: ContinuousClock.Instant) {
            for item in items {
                times[item, default: []].append(now)
            }
        }
    }
}

/// Drift correction's write scope (OrderWriteOrigin): while it is set, an automatic pass may also plan with these
/// items and write these keys, and nothing else of the user's. Nil outside a correction.
nonisolated enum DriftCorrectionScope {
    struct Scope: Equatable, Sendable {
        /// The misplaced items, by canonical identifier.
        var identifiers: Set<String>
        /// Their keys in the order table.
        var keys: Set<String>
        /// Ended when the pass returns, so work that inherited the task-local value writes nothing under it.
        var token = Token()
        /// What prepare approved for each moved item, checked again by the write itself (refusal(of:keyOf:)).
        var plan: [String: PlannedMove] = [:]
        /// The agreeing look's items: the only neighbours a moved item may be written beside.
        var agreeing: Set<String> = []
        /// Asked right before the store writes: the pass hasn't been interrupted, no user work waits, and every gate
        /// is still open. Nil: nothing to ask.
        var mayWriteNow: (@MainActor @Sendable () -> Bool)?

        /// Whether the pass this scope belongs to is still running.
        var isLive: Bool {
            token.isLive
        }

        static func == (lhs: Scope, rhs: Scope) -> Bool {
            lhs.identifiers == rhs.identifiers && lhs.keys == rhs.keys
        }
    }

    /// A pass's lifetime, shared by every copy of its scope.
    final class Token: @unchecked Sendable {
        private let lock = NSLock()
        private var live = true

        var isLive: Bool {
            lock.withLock { live }
        }

        func end() {
            lock.withLock { live = false }
        }
    }

    /// The scope the work running now writes under: nil outside a correction, and once its pass has ended.
    static var live: Scope? {
        current.flatMap { $0.isLive ? $0 : nil }
    }

    @TaskLocal static var current: Scope?
}
