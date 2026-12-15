//
//  MenuBarWalkTestDoubles.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
@testable import Thaw

/// Records which apps the walk read and how many it read at once.
final class WalkReadLog: Sendable {
    private struct State {
        var read: [pid_t] = []
        var returned: Set<pid_t> = []
        var current = 0
        var peak = 0
    }

    private let state = Mutex(State())

    var read: [pid_t] {
        state.withLock { $0.read }
    }

    var peak: Int {
        state.withLock { $0.peak }
    }

    var current: Int {
        state.withLock { $0.current }
    }

    /// Whether the read of pid has returned.
    func hasReturned(_ pid: pid_t) -> Bool {
        state.withLock { $0.returned.contains(pid) }
    }

    func enter(_ pid: pid_t) {
        state.withLock {
            $0.read.append(pid)
            $0.current += 1
            $0.peak = max($0.peak, $0.current)
        }
    }

    func leave(_ pid: pid_t? = nil) {
        state.withLock {
            $0.current -= 1
            if let pid { $0.returned.insert(pid) }
        }
    }
}

/// A value a fake read writes and the test reads.
final class WalkBox<Value: Sendable>: Sendable {
    private let state: Mutex<Value>

    init(_ value: Value) {
        state = Mutex(value)
    }

    var value: Value {
        state.withLock { $0 }
    }

    func set(_ value: Value) {
        state.withLock { $0 = value }
    }
}

/// Where fake reads wait until the test opens it. Each wait also ends at its safety timeout, so a mutation that makes the
/// walk wait for a read returns late, and fails an assertion, instead of hanging.
final class WalkGate: Sendable {
    private let group = DispatchGroup()
    private let isOpen = Atomic<Bool>(false)
    private let safety: TimeInterval

    init(safety: TimeInterval = 10) {
        self.safety = safety
        group.enter()
    }

    func open() {
        guard !isOpen.exchange(true, ordering: .relaxed) else { return }
        group.leave()
    }

    /// Waits for the gate, at most safety seconds.
    func wait() {
        _ = group.wait(timeout: .now() + safety)
    }
}

/// The walk's timers, fired by the test. A timer the test doesn't fire never goes off.
final class HandWalkTimers: Sendable {
    private struct Armed {
        let id: Int
        let purpose: MenuBarItemAXProvider.WalkTimerPurpose
        let owner: pid_t
        let fire: @Sendable () -> Void
    }

    private struct State {
        var nextID = 0
        var armed: [Armed] = []
    }

    private let state = Mutex(State())

    var timers: MenuBarItemAXProvider.WalkTimers {
        MenuBarItemAXProvider.WalkTimers { [self] purpose, owner, _, fire in
            let id = state.withLock { state in
                state.nextID += 1
                state.armed.append(Armed(id: state.nextID, purpose: purpose, owner: owner, fire: fire))
                return state.nextID
            }
            return { [self] in state.withLock { $0.armed.removeAll { $0.id == id } } }
        }
    }

    /// The owners with a timer of that purpose armed and not yet fired or cancelled.
    func armed(_ purpose: MenuBarItemAXProvider.WalkTimerPurpose) -> Set<pid_t> {
        state.withLock { Set($0.armed.filter { $0.purpose == purpose }.map(\.owner)) }
    }

    /// Fires the armed timers of that purpose, for owner or every owner, once each.
    ///
    /// - Returns: How many fired.
    @discardableResult
    func fire(_ purpose: MenuBarItemAXProvider.WalkTimerPurpose, owner: pid_t? = nil) -> Int {
        let due = state.withLock { state -> [Armed] in
            let due = state.armed.filter { $0.purpose == purpose && (owner == nil || $0.owner == owner) }
            state.armed.removeAll { armed in due.contains { $0.id == armed.id } }
            return due
        }
        for timer in due {
            timer.fire()
        }
        return due.count
    }
}

/// Waits until condition holds, polling, for at most safety. Returns whether it held, so a mutation that keeps it from
/// holding fails the test instead of hanging it.
@discardableResult
func walkEventually(safety: Duration = .seconds(30), _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + safety
    while !condition() {
        guard ContinuousClock.now < end else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}
