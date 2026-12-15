//
//  ModuleHost+Reopen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ModuleHost {
    // MARK: One Bounded, Guarded Path for Open (Amendment 3, Sol B2)

    func beginGuardedReopen(identifier: String, request: ForegroundRequest, waiters: [OnceWaiter]) {
        guard var record = slots[identifier],
              case var .running(running) = record.slot,
              hostPhase == .active
        else {
            waiters.forEach { $0.resume() }
            return
        }
        let now = environment.monotonicNow()
        let activeWaiters = partitionActiveLaunchWaiters(waiters, at: now)
        if now >= request.deadline {
            // Caller's absolute 15 s budget already expired before reopen dispatch (Sol B2).
            running.notice = .reopenUnavailable
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: activeWaiters)
            return
        }
        if let existing = running.pendingReopen {
            mergeIntoPendingReopen(
                identifier: identifier,
                record: &record,
                running: running,
                existing: existing,
                activeWaiters: activeWaiters,
                deadline: request.deadline
            )
            return
        }
        running.pendingReopen = makePendingReopen(
            identifier: identifier,
            running: running,
            activeWaiters: activeWaiters,
            deadline: request.deadline
        )
        record.slot = .running(running)
        slots[identifier] = record
    }

    private func makePendingReopen(
        identifier: String,
        running: RunningState,
        activeWaiters: [OnceWaiter],
        deadline: ContinuousClock.Instant
    ) -> PendingReopen {
        let opToken = nextOpToken()
        let targetIdentity = running.instance.identity
        let targetURL = running.instance.canonicalURL
        let verifyBundle = environment.verifyBundleBeforeLaunch
        let checkUnowned = environment.checkUnownedRunning
        let ensureEventSocketIntact = environment.ensureEventSocketIntact
        let bundleIdentifier = running.instance.manifest.bundleIdentifier
        let task = Task { @MainActor [weak self] in
            let check = await verifyBundle(targetURL)
            guard !Task.isCancelled, let self else { return }
            let unowned: UnownedPresenceResult = if check.verdict == .launch {
                await checkUnowned(targetURL, bundleIdentifier, self.allOwnedIdentities())
            } else {
                .absent
            }
            // Re-verify the module event socket before reopening. `reopenPreflightCompleted` rechecks the token, the
            // running identity, the host phase and the deadline after this await (#423 Sol 2, Opus S-A).
            await ensureEventSocketIntact()
            guard !Task.isCancelled else { return }
            self.transition(
                identifier,
                on: .reopenPreflightCompleted(opToken: opToken, identity: targetIdentity, check: check, unownedMatch: unowned)
            )
        }
        let timer = armReopenTimer(
            identifier: identifier,
            opToken: opToken,
            identity: targetIdentity,
            wakeAt: nextReopenWakeDeadline(for: activeWaiters, fallback: deadline)
        )
        return PendingReopen(
            opToken: opToken,
            deadline: deadline,
            task: task,
            timerTask: timer,
            waiters: activeWaiters
        )
    }

    private func mergeIntoPendingReopen(
        identifier: String,
        record: inout SlotRecord,
        running existingRunning: RunningState,
        existing existingPending: PendingReopen,
        activeWaiters: [OnceWaiter],
        deadline: ContinuousClock.Instant
    ) {
        var running = existingRunning
        var pending = existingPending
        pending.waiters.append(contentsOf: activeWaiters)
        pending.deadline = max(pending.deadline, deadline)
        pending.timerTask?.cancel()
        pending.timerTask = armReopenTimer(
            identifier: identifier,
            opToken: pending.opToken,
            identity: running.instance.identity,
            wakeAt: nextReopenWakeDeadline(for: pending.waiters, fallback: pending.deadline)
        )
        running.pendingReopen = pending
        record.slot = .running(running)
        slots[identifier] = record
    }

    func reduceReopenPreflightCompleted(
        identifier: String,
        opToken: UInt64,
        identity: ProcessIdentity,
        check: PreLaunchBundleCheck,
        unownedMatch: UnownedPresenceResult
    ) {
        guard var record = slots[identifier],
              case var .running(running) = record.slot,
              running.instance.identity == identity,
              let pending = running.pendingReopen,
              pending.opToken == opToken
        else { return }

        pending.timerTask?.cancel()
        let now = environment.monotonicNow()
        let activeWaiters = partitionActiveLaunchWaiters(pending.waiters, at: now)
        running.pendingReopen = nil

        guard hostPhase == .active else {
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: activeWaiters)
            return
        }
        guard now < pending.deadline else {
            running.notice = .reopenUnavailable
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: activeWaiters)
            return
        }
        guard isReopenPreflightValid(check: check, running: running) else {
            let verdict: ModuleLaunchVerdict = check.verdict == .launch ? .untrusted : check.verdict
            if var bundle = installed[identifier], Self.sameCanonicalPlace(bundle.canonicalURL, running.instance.canonicalURL) {
                bundle.verdict = verdict
                bundle.revision = nextCatalogRevision()
                installed[identifier] = bundle
            }
            running.notice = .reopenRefused(verdict)
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: activeWaiters)
            return
        }
        if unownedMatch != .absent {
            let pid: pid_t? = if case let .present(foundPID) = unownedMatch { foundPID } else { nil }
            running.notice = .unmanagedInstancePresent(pid: pid)
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: activeWaiters)
            return
        }
        dispatchVerifiedReopen(
            identifier: identifier,
            record: &record,
            running: running,
            identity: identity,
            deadline: pending.deadline,
            waiters: activeWaiters
        )
    }

    func reduceReopenTimedOut(identifier: String, opToken: UInt64, identity: ProcessIdentity) {
        guard var record = slots[identifier],
              case var .running(running) = record.slot,
              running.instance.identity == identity,
              var pending = running.pendingReopen,
              pending.opToken == opToken
        else { return }

        let now = environment.monotonicNow()
        let remainingWaiters = partitionActiveLaunchWaiters(pending.waiters, at: now)
        if now >= pending.deadline {
            pending.task?.cancel()
            pending.timerTask?.cancel()
            running.pendingReopen = nil
            running.notice = .reopenUnavailable
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: remainingWaiters)
            return
        }
        // Independent per-waiter expiry: earlier callers settled above; keep later callers on their own remaining budget.
        pending.waiters = remainingWaiters
        pending.timerTask?.cancel()
        pending.timerTask = armReopenTimer(
            identifier: identifier,
            opToken: opToken,
            identity: identity,
            wakeAt: nextReopenWakeDeadline(for: remainingWaiters, fallback: pending.deadline)
        )
        running.pendingReopen = pending
        record.slot = .running(running)
        slots[identifier] = record
    }

    private func nextReopenWakeDeadline(for waiters: [OnceWaiter], fallback: ContinuousClock.Instant) -> ContinuousClock.Instant {
        waiters.map(\.deadline).min() ?? fallback
    }

    /// Sleeps until `wakeAt` by computing remaining time inside the task and re-checking at wake (Sol B2).
    private func armReopenTimer(
        identifier: String,
        opToken: UInt64,
        identity: ProcessIdentity,
        wakeAt: ContinuousClock.Instant
    ) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let remaining = Self.remainingSeconds(until: wakeAt, from: self.environment.monotonicNow())
                if remaining <= 0 {
                    self.transition(identifier, on: .reopenTimedOut(opToken: opToken, identity: identity))
                    return
                }
                await self.environment.waitForLaunchTimeout(remaining)
                guard !Task.isCancelled else { return }
                if self.environment.monotonicNow() >= wakeAt {
                    self.transition(identifier, on: .reopenTimedOut(opToken: opToken, identity: identity))
                    return
                }
            }
        }
    }

    private func isReopenPreflightValid(check: PreLaunchBundleCheck, running: RunningState) -> Bool {
        guard check.verdict == .launch,
              let verifiedManifest = check.manifest,
              verifiedManifest.identifier == running.instance.identifier,
              verifiedManifest.bundleIdentifier == running.instance.manifest.bundleIdentifier,
              let verifiedURL = check.canonicalURL
        else { return false }
        return Self.sameCanonicalPlace(verifiedURL, running.instance.canonicalURL)
    }

    private func dispatchVerifiedReopen(
        identifier: String,
        record: inout SlotRecord,
        running existing: RunningState,
        identity: ProcessIdentity,
        deadline: ContinuousClock.Instant,
        waiters: [OnceWaiter]
    ) {
        var running = existing
        let commitDeadline = deadline
        let outcome = running.instance.process.requestReopen { [weak self] in
            guard let self else { return false }
            return self.environment.monotonicNow() < commitDeadline
        }
        switch outcome {
        case .dispatched:
            running.notice = nil
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: waiters)
        case .refused, .expiredBeforeSend:
            running.notice = .reopenUnavailable
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: waiters)
        case .postSendMismatch:
            // Amendment 3: log, refresh the row, and do nothing else (zero fallback spawn).
            Self.diagLog.warning("Module \(Self.moduleLogToken(identifier)) pid \(Int(identity.pid)) failed post-reopen identity verification; refreshing row")
            running.notice = .reopenUnavailable
            commitReopenRunningState(identifier: identifier, record: &record, running: running, waiters: waiters)
        case .exited:
            handleExitedBeforeReopen(
                identifier: identifier,
                record: &record,
                running: running,
                identity: identity,
                deadline: deadline,
                waiters: waiters
            )
        }
    }

    private func handleExitedBeforeReopen(
        identifier: String,
        record: inout SlotRecord,
        running: RunningState,
        identity: ProcessIdentity,
        deadline: ContinuousClock.Instant,
        waiters: [OnceWaiter]
    ) {
        record.slot = .running(running)
        slots[identifier] = record
        reduceProcessExited(identifier: identifier, identity: identity)
        if let request = ForegroundRequest(deadline: deadline).active(at: environment.monotonicNow()) {
            _ = attachForegroundToScheduledRestart(identifier: identifier, request: request)
        }
        waiters.forEach { $0.resume() }
    }

    private func commitReopenRunningState(
        identifier: String,
        record: inout SlotRecord,
        running: RunningState,
        waiters: [OnceWaiter]
    ) {
        record.slot = .running(running)
        slots[identifier] = record
        syncDerivedState()
        waiters.forEach { $0.resume() }
    }
}
