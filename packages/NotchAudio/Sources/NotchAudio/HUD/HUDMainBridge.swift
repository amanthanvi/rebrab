//
//  HUDMainBridge.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What asking the main actor gave.
enum HUDBridgeAnswer<Answer: Sendable>: Sendable {
    case answered(Answer)
    /// The main actor didn't start on it before the deadline; it never will.
    case noAnswer
    /// The main actor started on it, but finished after the deadline: its effects happened, and the
    /// answer isn't used.
    case late
}

/// Asks the main actor something from the writer's queue and waits, but never past a deadline
/// (S10 plan §3). The lock is held only to change state, never while the body runs, so the
/// writer's timeout never waits on the main actor. A body that hasn't started by then never runs.
struct HUDMainBridge: Sendable {
    /// A test with a manual clock can wait for an acknowledgement without spending its simulated budget.
    var waitForAnswer: @Sendable (DispatchSemaphore, Duration) -> Void = { done, remaining in
        let (seconds, attoseconds) = remaining.components
        let nanos = Double(seconds) * 1e9 + Double(attoseconds) / 1e9
        _ = done.wait(timeout: .now() + .nanoseconds(Int(nanos)))
    }

    func ask<Answer: Sendable>(
        until deadline: ContinuousClock.Instant,
        now: @Sendable () -> ContinuousClock.Instant,
        onMain: DispatchQueue = .main,
        _ body: @escaping @MainActor @Sendable () -> Answer
    ) -> HUDBridgeAnswer<Answer> {
        let exchange = HUDExchange<Answer>()
        onMain.async {
            MainActor.assumeIsolated {
                guard exchange.begin() else { return }
                exchange.finish(body())
            }
        }
        let remaining = deadline - now()
        if remaining > .zero { waitForAnswer(exchange.done, remaining) }
        return exchange.settle()
    }
}

/// One question to the main actor, and its answer if it came in time.
private final class HUDExchange<Answer: Sendable>: @unchecked Sendable {
    private enum State {
        case waiting
        case running
        case answered(Answer)
        /// The writer gave up before the body started.
        case abandoned
        /// The writer gave up while the body ran.
        case abandonedWhileRunning
    }

    private let lock = NSLock()
    private var state = State.waiting
    let done = DispatchSemaphore(value: 0)

    /// On the main actor: whether the body may run.
    func begin() -> Bool {
        lock.withLock {
            guard case .waiting = state else { return false }
            state = .running
            return true
        }
    }

    func finish(_ answer: Answer) {
        lock.withLock {
            if case .running = state { state = .answered(answer) }
        }
        done.signal()
    }

    /// On the writer's queue, at the answer or the deadline.
    func settle() -> HUDBridgeAnswer<Answer> {
        lock.withLock {
            switch state {
            case let .answered(answer): return .answered(answer)
            case .waiting, .abandoned:
                state = .abandoned
                return .noAnswer
            case .running, .abandonedWhileRunning:
                state = .abandonedWhileRunning
                return .late
            }
        }
    }
}
