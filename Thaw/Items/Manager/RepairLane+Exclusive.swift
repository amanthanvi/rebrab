//
//  RepairLane+Exclusive.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension RepairLane {
    /// Clock and sleeper used by stale-holder expiry and exclusive-drain timeouts.
    /// Production uses `ContinuousClock`; tests can drive both deterministically without wall-clock races.
    struct TimerClock {
        var now: @MainActor @Sendable () -> ContinuousClock.Instant
        var sleepUntil: @MainActor @Sendable (ContinuousClock.Instant) async -> Void
        var sleepFor: @MainActor @Sendable (Duration) async -> Void

        static var live: Self {
            Self(
                now: { .now },
                sleepUntil: { deadline in try? await Task.sleep(until: deadline, clock: .continuous) },
                sleepFor: { duration in try? await Task.sleep(for: duration) }
            )
        }
    }

    /// Waits up to `timeout` for any active or taken-over holder to leave cleanly, without ever
    /// taking over a live or stale holder, and returns an exclusive hold that normal waiters cannot take over.
    func enterExclusive(
        _ work: RepairOrchestrator.Work,
        timeout: Duration
    ) async -> ExclusiveEnterResult {
        guard !Task.isCancelled else { return .cancelled }
        nextToken += 1
        let hold = Hold(work: work, token: nextToken, lane: self, isExclusive: true)
        guard holder != nil || !takenOverTokens.isEmpty else {
            admit(hold, at: timerClock.now())
            holderTask = Self.currentTaskID()
            return .admitted(hold)
        }
        let sleepFor = timerClock.sleepFor
        let timeoutTask = Task { @MainActor [weak self] in
            await sleepFor(timeout)
            guard !Task.isCancelled else { return }
            self?.timeoutWaiter(hold)
        }
        defer { timeoutTask.cancel() }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enqueue(Waiter(hold: hold, priority: .user, continuation: continuation))
                staleTimerTask?.cancel()
                staleTimerTask = nil
                staleTimerHolder = nil
            }
        } onCancel: {
            timeoutTask.cancel()
            Task { @MainActor [weak self] in
                self?.cancelWaiter(hold)
            }
        }
        switch outcome {
        case .admitted:
            guard !Task.isCancelled else { leave(hold); return .cancelled }
            if holder == hold { holderTask = Self.currentTaskID() }
            return .admitted(hold)
        case .cancelled:
            return .cancelled
        case .timedOut:
            return .timedOut
        }
    }

    private func timeoutWaiter(_ hold: Hold) {
        guard let index = waiters.firstIndex(where: { $0.hold == hold }) else {
            return
        }
        waiters.remove(at: index).continuation.resume(returning: .timedOut)
        resumeSchedulingAfterWaiterRemoved()
    }

    func resumeSchedulingAfterWaiterRemoved() {
        if holder == nil {
            admitNextWaiter()
        } else if !waiters.isEmpty {
            armStaleTimer()
        }
    }
}
