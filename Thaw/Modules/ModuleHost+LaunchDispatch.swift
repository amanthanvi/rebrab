//
//  ModuleHost+LaunchDispatch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ModuleHost {
    func partitionActiveLaunchWaiters(
        _ waiters: [OnceWaiter],
        at now: ContinuousClock.Instant
    ) -> [OnceWaiter] {
        var active: [OnceWaiter] = []
        for waiter in waiters {
            if now >= waiter.deadline {
                waiter.resume()
            } else {
                active.append(waiter)
            }
        }
        return active
    }

    func launchCallerWake(for attempt: LaunchAttempt) -> ContinuousClock.Instant {
        let callerWake = (attempt.waiters + attempt.reopenWaiters).map(\.deadline).min() ?? attempt.callerDeadline
        return min(attempt.callerDeadline, callerWake, attempt.foreground?.deadline ?? attempt.callerDeadline)
    }

    /// Compute the remaining sleep when the task enters and recheck the clock when it wakes.
    func armLaunchCallerTimer(identifier: String, attempt: LaunchAttempt) -> Task<Void, Never> {
        let opToken = attempt.opToken
        let wakeAt = launchCallerWake(for: attempt)
        return Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let remaining = Self.remainingSeconds(until: wakeAt, from: self.environment.monotonicNow())
                if remaining <= 0 {
                    self.transition(identifier, on: .launchCallerTimedOut(opToken: opToken))
                    return
                }
                await self.environment.waitForLaunchTimeout(remaining)
                guard !Task.isCancelled else { return }
                if self.environment.monotonicNow() >= wakeAt {
                    self.transition(identifier, on: .launchCallerTimedOut(opToken: opToken))
                    return
                }
            }
        }
    }

    func isCurrentPreSpawnCandidate(identifier: String, attempt: LaunchAttempt) -> Bool {
        guard let currentBundle = installed[identifier] else { return false }
        return currentBundle.revision == attempt.catalogRevision && currentBundle.verdict == .launch
    }

    /// Re-projects the current catalog without applying a stale verifier result.
    func finishStalePreflight(identifier: String, record: inout SlotRecord, attempt: LaunchAttempt) {
        let outcome: IdleOutcome = if let verdict = installed[identifier]?.verdict, verdict != .launch {
            .refused(verdict)
        } else {
            .stopped
        }
        if case .refused = outcome {
            record.roleGeneration = nextGeneration()
        }
        let pending = PendingStart(foreground: attempt.foreground)
        attempt.operationTask?.cancel()
        finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: outcome, notice: nil)
        guard outcome == .stopped else { return }
        dispatchHandoverIfEligible(identifier: identifier, pendingStart: pending, shouldAutoHandover: false)
    }

    func enqueueQueuedSpawn(
        identifier: String,
        record: inout SlotRecord,
        attempt: inout LaunchAttempt,
        canonicalURL: URL,
        teamID: String
    ) {
        attempt.phase = .queuedSpawn(verifiedCanonicalURL: canonicalURL, teamID: teamID)
        let opToken = attempt.opToken
        let launchFn = environment.launch
        let beforeDispatch = environment.beforeSpawnDispatch
        let ensureEventSocketIntact = environment.ensureEventSocketIntact
        attempt.operationTask = Task { @MainActor [weak self] in
            await beforeDispatch()
            // Re-verify the module event socket before LaunchServices. The claim below rechecks the token, cancellation,
            // host phase, enablement, catalog revision and deadline after this await (#423 Sol 2, Opus S-A).
            await ensureEventSocketIntact()
            guard !Task.isCancelled, let self, let issued = self.claimQueuedSpawnForIssuance(identifier: identifier, opToken: opToken) else {
                return
            }
            // Committed `.spawning` synchronously above with zero suspension points before LaunchServices.
            do {
                let rawProcess = try await launchFn(issued.canonicalURL, true) {
                    self.environment.monotonicNow() < issued.deadline
                }
                self.transition(identifier, on: .launchReturned(opToken: opToken, process: rawProcess))
            } catch {
                self.transition(identifier, on: .launchThrew(opToken: opToken, error: error))
            }
        }
        record.slot = .launching(attempt)
        slots[identifier] = record
        syncDerivedState()
    }

    /// Re-verifies token, catalog revision, eligibility, cancellation, and absolute deadline right before LaunchServices (Sol B1, B2).
    private func claimQueuedSpawnForIssuance(identifier: String, opToken: UInt64) -> (canonicalURL: URL, deadline: ContinuousClock.Instant)? {
        guard var record = slots[identifier],
              case var .launching(attempt) = record.slot,
              attempt.opToken == opToken,
              case let .queuedSpawn(verifiedCanonicalURL, teamID) = attempt.phase
        else { return nil }

        if attempt.cancelRequested || hostPhase != .active {
            finishExitedOrFailedSpawn(identifier: identifier, record: &record, attempt: attempt)
            return nil
        }
        guard isEnabled(identifier) else {
            finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: .stopped, notice: nil)
            return nil
        }
        guard isCurrentPreSpawnCandidate(identifier: identifier, attempt: attempt) else {
            finishStalePreflight(identifier: identifier, record: &record, attempt: attempt)
            return nil
        }
        // The live launcher checks again after preparing the configuration.
        guard environment.monotonicNow() < attempt.callerDeadline else {
            finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: .launchFailed, notice: nil)
            return nil
        }
        attempt.canonicalURL = verifiedCanonicalURL
        attempt.phase = .spawning(verifiedCanonicalURL: verifiedCanonicalURL, teamID: teamID)
        record.slot = .launching(attempt)
        slots[identifier] = record
        syncDerivedState()
        return (verifiedCanonicalURL, attempt.callerDeadline)
    }

    /// Starts the enabled replacement against the current catalog with a fresh launch budget.
    func dispatchHandoverIfEligible(
        identifier: String,
        pendingStart: PendingStart?,
        shouldAutoHandover: Bool
    ) {
        guard hostPhase == .active,
              isEnabled(identifier),
              installed[identifier]?.verdict == .launch,
              pendingStart != nil || shouldAutoHandover
        else { return }
        let foreground = pendingStart?.foreground?.active(at: environment.monotonicNow())
        transition(identifier, on: .startRequested(foreground: foreground))
    }

    func finishExitedOrFailedSpawn(identifier: String, record: inout SlotRecord, attempt: LaunchAttempt) {
        let pending = (hostPhase == .active && attempt.cancelRequested) ? attempt.pendingStart : nil
        let shouldAutoHandover = hostPhase == .active
            && attempt.cancelRequested
            && (attempt.cancelReason == .bundleReplaced || attempt.cancelReason == .bundleRemoved)
            && isEnabled(identifier)
        let outcome: IdleOutcome = attempt.cancelRequested ? attempt.cancelOutcome : .launchFailed
        finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: outcome, notice: nil)
        dispatchHandoverIfEligible(identifier: identifier, pendingStart: pending, shouldAutoHandover: shouldAutoHandover)
    }

    func finishLaunchingToIdle(
        identifier: String,
        record: inout SlotRecord,
        attempt: LaunchAttempt,
        outcome: IdleOutcome,
        notice: SlotNotice?
    ) {
        cancelAttemptTimersAndResumeWaiters(attempt)
        record.slot = .idle(outcome: outcome, restartTask: nil, notice: notice)
        slots[identifier] = record
        refreshIfPathWithheld(attempt.canonicalURL)
        syncDerivedState()
    }

    func cancelAttemptTimersAndResumeWaiters(_ attempt: LaunchAttempt) {
        attempt.callerTimerTask?.cancel()
        attempt.pollTask?.cancel()
        attempt.waiters.forEach { $0.resume() }
        attempt.reopenWaiters.forEach { $0.resume() }
    }

    func reduceLaunchCallerTimedOut(identifier: String, opToken: UInt64) {
        guard var record = slots[identifier],
              case var .launching(attempt) = record.slot,
              attempt.opToken == opToken
        else { return }

        guard !attempt.cancelRequested, hostPhase == .active else { return }
        let now = environment.monotonicNow()

        switch attempt.phase {
        case .preflighting, .queuedSpawn:
            if !isCurrentPreSpawnCandidate(identifier: identifier, attempt: attempt) {
                finishStalePreflight(identifier: identifier, record: &record, attempt: attempt)
                return
            }
        case .spawning, .verifying:
            break
        }

        if now < attempt.callerDeadline {
            expireLaunchWaiters(&attempt, at: now)
            rearmLaunchCallerTimer(identifier: identifier, record: &record, attempt: &attempt)
            return
        }

        switch attempt.phase {
        case .preflighting, .queuedSpawn:
            attempt.operationTask?.cancel()
            finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: .launchFailed, notice: nil)

        case .spawning:
            keepExpiredSpawnReserved(identifier: identifier, record: &record, attempt: &attempt)

        case let .verifying(instance, _, _):
            attempt.operationTask?.cancel()
            attempt.pollTask?.cancel()
            cancelAttemptTimersAndResumeWaiters(attempt)
            enterStopping(
                identifier: identifier,
                instance: instance,
                quitSentAt: nil,
                isExplicitRetry: false,
                showUnresolvedWhileStopping: false,
                exitOutcome: .launchFailed,
                reason: .launchTimedOut,
                pendingStart: nil,
                diskChanged: attempt.diskChanged
            )
        }
    }

    private func keepExpiredSpawnReserved(identifier: String, record: inout SlotRecord, attempt: inout LaunchAttempt) {
        // Amendment 1: NO hard ceiling — keep slot reserved in `.launching(.spawning)` until
        // LaunchServices settles, settle callers immediately, and show "Still starting…".
        attempt.callerTimerTask?.cancel()
        attempt.callerTimerTask = nil
        attempt.timedOutForCallers = true
        attempt.cancelRequested = true
        attempt.cancelOutcome = .launchFailed
        attempt.cancelReason = .launchTimedOut
        let waiters = attempt.waiters + attempt.reopenWaiters
        attempt.waiters = []
        attempt.reopenWaiters = []
        record.slot = .launching(attempt)
        slots[identifier] = record
        syncDerivedState()
        waiters.forEach { $0.resume() }
    }

    private func expireLaunchWaiters(_ attempt: inout LaunchAttempt, at now: ContinuousClock.Instant) {
        let foregroundExpired = (attempt.foreground?.deadline).map { now >= $0 } ?? false
        let activeReopenWaiters = partitionActiveLaunchWaiters(attempt.reopenWaiters, at: now)
        attempt.timedOutForCallers = attempt.timedOutForCallers
            || foregroundExpired || activeReopenWaiters.count < attempt.reopenWaiters.count
        attempt.foreground = attempt.foreground?.active(at: now)
        attempt.reopenWaiters = activeReopenWaiters
        attempt.waiters = partitionActiveLaunchWaiters(attempt.waiters, at: now)
    }

    func rearmLaunchCallerTimer(
        identifier: String,
        record: inout SlotRecord,
        attempt: inout LaunchAttempt
    ) {
        attempt.callerTimerTask?.cancel()
        attempt.callerTimerTask = armLaunchCallerTimer(identifier: identifier, attempt: attempt)
        commitLaunchAttempt(identifier: identifier, record: &record, attempt: attempt)
    }

    func commitLaunchAttempt(identifier: String, record: inout SlotRecord, attempt: LaunchAttempt) {
        record.slot = .launching(attempt)
        slots[identifier] = record
        syncDerivedState()
    }
}
