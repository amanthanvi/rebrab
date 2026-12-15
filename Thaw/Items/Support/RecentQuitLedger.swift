//
//  RecentQuitLedger.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Bounded ring of recent process launches and quits observed by `RunningApplicationsWatcher`.
///
/// Used at cache publication to reject stale scans whose first-seen candidate owners quit
/// after the scan's liveness snapshot was read, without restarting scans for unrelated
/// background helper churn (wringer 02#8).
nonisolated struct RecentQuitLedger: Equatable, Sendable {
    enum EventKind: Equatable, Sendable {
        case quit
        case launched
    }

    struct Event: Equatable, Sendable {
        let sequence: UInt64
        let kind: EventKind
        let pid: pid_t
        let bundleIdentifier: String?
    }

    let capacity: Int
    private(set) var sequence: UInt64 = 0
    private(set) var oldestRetainedSequence: UInt64 = 0
    private var hasEvicted = false
    private var events: [Event] = []

    init(capacity: Int = 128) {
        self.capacity = max(1, capacity)
    }

    mutating func recordQuit(pid: pid_t, bundleIdentifier: String?) {
        append(kind: .quit, pid: pid, bundleIdentifier: bundleIdentifier)
    }

    mutating func recordLaunch(pid: pid_t, bundleIdentifier: String?) {
        append(kind: .launched, pid: pid, bundleIdentifier: bundleIdentifier)
    }

    /// Returns `true` when any candidate in `items` belongs to an owner that quit after
    /// `baseSequence` (and was not subsequently relaunched under the same PID, or same bundle
    /// for ownerless/no-process candidates), OR when the bounded ring overflowed past
    /// `baseSequence` (failing closed so an evicted quit can never publish a ghost item).
    func hasDepartedCandidate(among items: [MenuBarItem], since baseSequence: UInt64) -> Bool {
        guard !items.isEmpty, baseSequence < sequence else { return false }
        // Ring overflow: at least one event strictly after `baseSequence` was evicted,
        // so fail closed and let a fresh scan re-read liveness.
        if hasEvicted, oldestRetainedSequence > 0, baseSequence < oldestRetainedSequence - 1 {
            return true
        }
        let departed = departedSets(since: baseSequence)
        return items.contains { item in
            let pid = item.sourcePID ?? item.ownerPID
            if pid > 0 {
                return departed.pids.contains(pid)
            }
            return item.tag.namespace.bundleIdentifier.map(departed.bundles.contains) ?? false
        }
    }

    private func departedSets(since baseSequence: UInt64) -> (pids: Set<pid_t>, bundles: Set<String>) {
        var quitPIDs = Set<pid_t>()
        var quitBundles = Set<String>()
        for event in events where event.sequence > baseSequence {
            switch event.kind {
            case .quit:
                if event.pid > 0 { quitPIDs.insert(event.pid) }
                if let bundle = event.bundleIdentifier { quitBundles.insert(bundle) }
            case .launched:
                // Never let a new-PID bundle launch clear an earlier different-PID quit for
                // PID-bearing candidates: only exact PID reuse clears `quitPIDs`, while
                // bundle-level launch superseding applies exclusively to ownerless (PID == 0) items.
                if event.pid > 0 { quitPIDs.remove(event.pid) }
                if let bundle = event.bundleIdentifier { quitBundles.remove(bundle) }
            }
        }
        return (quitPIDs, quitBundles)
    }

    private mutating func append(kind: EventKind, pid: pid_t, bundleIdentifier: String?) {
        sequence &+= 1
        events.append(Event(sequence: sequence, kind: kind, pid: pid, bundleIdentifier: bundleIdentifier))
        if events.count > capacity {
            events.removeFirst(events.count - capacity)
            hasEvicted = true
            oldestRetainedSequence = events.first?.sequence ?? sequence
        } else if !hasEvicted, events.count == 1 {
            oldestRetainedSequence = sequence
        }
    }
}
