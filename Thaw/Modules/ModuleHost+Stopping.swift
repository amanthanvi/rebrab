//
//  ModuleHost+Stopping.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ModuleHost {
    // MARK: Unified Stopping, Retry Stop, Exact-Exit Handover

    /// Every branch publishes the new enrollment snapshot and, unless the host is quitting, closes the stopped
    /// role's socket, so no stopped module stays enrolled (#423).
    func reduceStopRequested(identifier: String, reason: StopReason) {
        guard var record = slots[identifier] else { return }
        defer { syncAndDisconnectIfNotQuitting(identifier: identifier) }
        switch record.slot {
        case let .idle(outcome, restartTask, _):
            stopIdleSlot(identifier: identifier, record: &record, outcome: outcome, restartTask: restartTask)
        case let .launching(attempt):
            stopLaunchingSlot(identifier: identifier, record: &record, attempt: attempt, reason: reason)
        case let .running(running):
            stopRunningSlot(identifier: identifier, running: running, reason: reason)
        case var .stopping(stopping):
            if reason == .userDisable || reason == .bundleRemoved || reason == .hostShutdown {
                stopping.pendingStart = nil
            }
            if reason == .bundleReplaced || reason == .bundleRemoved {
                stopping.diskChanged = true
            }
            record.slot = .stopping(stopping)
            slots[identifier] = record
            syncDerivedState()
        case let .stopUnresolved(unresolved):
            // Never wipe `.stopUnresolved` to `.stopped`, and NEVER escalate on ordinary stopRequested (Amendment 4)!
            let nextPending: PendingStart? = (reason == .userDisable || reason == .bundleRemoved || reason == .hostShutdown)
                ? nil
                : unresolved.pendingStart
            enterStopping(
                identifier: identifier,
                instance: unresolved.instance,
                quitSentAt: unresolved.quitSentAt,
                isExplicitRetry: false,
                showUnresolvedWhileStopping: true,
                exitOutcome: unresolved.exitOutcome,
                reason: reason,
                pendingStart: nextPending,
                diskChanged: unresolved.diskChanged || reason == .bundleReplaced || reason == .bundleRemoved
            )
        }
    }

    private func stopIdleSlot(
        identifier: String,
        record: inout SlotRecord,
        outcome: IdleOutcome,
        restartTask: Task<Void, Never>?
    ) {
        restartTask?.cancel()
        let nextOutcome: IdleOutcome = switch outcome {
        case .restarting: .stopped
        case .initial, .stopped, .refused, .gaveUp, .launchFailed: outcome
        }
        record.slot = .idle(outcome: nextOutcome, restartTask: nil, notice: nil)
        if hostPhase == .active {
            record.roleGeneration = nextGeneration()
        }
        slots[identifier] = record
        syncDerivedState()
    }

    private func stopLaunchingSlot(
        identifier: String,
        record: inout SlotRecord,
        attempt existing: LaunchAttempt,
        reason: StopReason
    ) {
        let pending = pendingStartForReplacedLaunch(identifier: identifier, attempt: existing, reason: reason)
        var attempt = existing
        attempt.foreground = nil
        let waiters = attempt.waiters + attempt.reopenWaiters
        attempt.waiters = []
        attempt.reopenWaiters = []
        switch attempt.phase {
        case .preflighting, .queuedSpawn:
            stopPreSpawnLaunch(identifier: identifier, record: &record, attempt: attempt, reason: reason, pendingStart: pending)
        case .spawning:
            // Amendment 1: keep slot reserved in `.launching(.spawning)` until OS settles!
            attempt.cancelRequested = true
            attempt.cancelOutcome = .stopped
            attempt.cancelReason = reason
            attempt.pendingStart = pending
            attempt.diskChanged = attempt.diskChanged || reason == .bundleReplaced || reason == .bundleRemoved
            attempt.callerTimerTask?.cancel()
            attempt.callerTimerTask = nil
            record.slot = .launching(attempt)
            if hostPhase == .active { record.roleGeneration = nextGeneration() }
            slots[identifier] = record
            syncDerivedState()
        case let .verifying(instance, _, _):
            attempt.operationTask?.cancel()
            attempt.callerTimerTask?.cancel()
            attempt.pollTask?.cancel()
            enterStopping(
                identifier: identifier,
                instance: instance,
                quitSentAt: nil,
                isExplicitRetry: false,
                showUnresolvedWhileStopping: false,
                exitOutcome: .stopped,
                reason: reason,
                pendingStart: pending,
                diskChanged: attempt.diskChanged || reason == .bundleReplaced || reason == .bundleRemoved
            )
        }
        waiters.forEach { $0.resume() }
    }

    private func stopPreSpawnLaunch(
        identifier: String,
        record: inout SlotRecord,
        attempt: LaunchAttempt,
        reason: StopReason,
        pendingStart: PendingStart?
    ) {
        attempt.operationTask?.cancel()
        attempt.callerTimerTask?.cancel()
        record.slot = .idle(outcome: .stopped, restartTask: nil, notice: nil)
        if hostPhase == .active { record.roleGeneration = nextGeneration() }
        slots[identifier] = record
        refreshIfPathWithheld(attempt.canonicalURL)
        syncDerivedState()
        let shouldAutoHandover = (reason == .bundleReplaced || reason == .bundleRemoved) && isEnabled(identifier)
        dispatchHandoverIfEligible(identifier: identifier, pendingStart: pendingStart, shouldAutoHandover: shouldAutoHandover)
    }

    private func pendingStartForReplacedLaunch(
        identifier: String,
        attempt: LaunchAttempt,
        reason: StopReason
    ) -> PendingStart? {
        guard reason == .bundleReplaced || reason == .bundleRemoved, hostPhase == .active, isEnabled(identifier) else { return nil }
        return (attempt.pendingStart ?? PendingStart()).adding(attempt.foreground)
    }

    private func stopRunningSlot(identifier: String, running: RunningState, reason: StopReason) {
        running.pendingReopen?.task?.cancel()
        running.pendingReopen?.timerTask?.cancel()
        let reopenWaiters = running.pendingReopen?.waiters ?? []
        Self.diagLog.info("Stopping module \(Self.moduleLogToken(identifier)), pid \(Int(running.instance.identity.pid))")
        let bundleChanged = reason == .bundleReplaced || reason == .bundleRemoved
        let pending: PendingStart? = if bundleChanged, hostPhase == .active, isEnabled(identifier), let reopen = running.pendingReopen
        {
            PendingStart(foreground: ForegroundRequest(deadline: reopen.deadline))
        } else {
            nil
        }
        reportQuit(running.instance)
        enterStopping(
            identifier: identifier,
            instance: running.instance,
            quitSentAt: nil,
            isExplicitRetry: false,
            showUnresolvedWhileStopping: false,
            exitOutcome: .stopped,
            reason: reason,
            pendingStart: pending,
            diskChanged: running.diskChanged || bundleChanged
        )
        reopenWaiters.forEach { $0.resume() }
    }

    func reduceRetryStopRequested(identifier: String, targetIdentity: ProcessIdentity) {
        guard let record = slots[identifier],
              case let .stopUnresolved(unresolved) = record.slot,
              unresolved.instance.identity == targetIdentity,
              unresolved.instance.identifier == identifier
        else {
            syncDerivedState()
            return
        }
        defer { syncAndDisconnectIfNotQuitting(identifier: identifier) }
        if unresolved.instance.process.liveness() == .exited {
            completeOwnedExit(
                identifier: identifier,
                instance: unresolved.instance,
                exitOutcome: unresolved.exitOutcome,
                reason: unresolved.reason,
                pendingStart: unresolved.pendingStart
            )
            return
        }
        enterStopping(
            identifier: identifier,
            instance: unresolved.instance,
            quitSentAt: unresolved.quitSentAt,
            isExplicitRetry: true,
            showUnresolvedWhileStopping: true,
            exitOutcome: unresolved.exitOutcome,
            reason: unresolved.reason,
            pendingStart: unresolved.pendingStart,
            diskChanged: unresolved.diskChanged
        )
    }

    func enterStopping(
        identifier: String,
        instance: OwnedInstance,
        quitSentAt priorQuitSentAt: Date?,
        isExplicitRetry: Bool,
        showUnresolvedWhileStopping: Bool,
        exitOutcome: IdleOutcome,
        reason: StopReason,
        pendingStart: PendingStart?,
        diskChanged: Bool
    ) {
        if instance.process.liveness() == .exited {
            completeOwnedExit(identifier: identifier, instance: instance, exitOutcome: exitOutcome, reason: reason, pendingStart: pendingStart)
            return
        }
        let initial = sendInitialPoliteQuitIfNeeded(
            instance: instance,
            priorQuitSentAt: priorQuitSentAt,
            isExplicitRetry: isExplicitRetry
        )
        if initial.exited {
            completeOwnedExit(identifier: identifier, instance: instance, exitOutcome: exitOutcome, reason: reason, pendingStart: pendingStart)
            return
        }
        var record = ensureSlotRecord(for: identifier)
        let stopToken = nextOpToken()
        let now = environment.monotonicNow()
        let phase: StopPhase = if !isExplicitRetry {
            .automatic(deadline: now + .seconds(environment.stopRetryDelays.reduce(0, +)))
        } else if let acceptedAt = initial.retryAcceptedQuitAt {
            .retryGrace(acceptedAt: acceptedAt, forceAt: acceptedAt + .seconds(environment.retryForceGraceSeconds))
        } else {
            .retryAwaitingPoliteQuit(quitWaitDeadline: now + .seconds(environment.stopRetryDelays.reduce(0, +)))
        }
        var stopping = StoppingState(
            stopToken: stopToken,
            instance: instance,
            quitSentAt: initial.quitSentAt,
            retryAcceptedQuitAt: initial.retryAcceptedQuitAt,
            escalationSent: false,
            isExplicitRetry: isExplicitRetry,
            showUnresolvedWhileStopping: showUnresolvedWhileStopping,
            exitOutcome: exitOutcome,
            reason: reason,
            pendingStart: pendingStart,
            phase: phase,
            retryTask: nil,
            diskChanged: diskChanged
        )
        armExitWatch(for: instance)
        stopping.retryTask = armStopSchedule(for: stopping, identifier: identifier)
        record.slot = .stopping(stopping)
        if hostPhase == .active { record.roleGeneration = nextGeneration() }
        slots[identifier] = record
        syncDerivedState()
    }

    private func sendInitialPoliteQuitIfNeeded(
        instance: OwnedInstance,
        priorQuitSentAt: Date?,
        isExplicitRetry: Bool
    ) -> (quitSentAt: Date?, retryAcceptedQuitAt: ContinuousClock.Instant?, exited: Bool) {
        var quitSentAt = priorQuitSentAt
        var retryAcceptedQuitAt: ContinuousClock.Instant?
        guard isExplicitRetry || quitSentAt == nil, instance.process.liveness() == .alive else {
            return (quitSentAt, retryAcceptedQuitAt, false)
        }
        if instance.process.requestTermination() {
            quitSentAt = quitSentAt ?? environment.now()
            if isExplicitRetry {
                retryAcceptedQuitAt = environment.monotonicNow()
            }
        }
        return (quitSentAt, retryAcceptedQuitAt, instance.process.liveness() == .exited)
    }

    func reduceStopTick(identifier: String, stopToken: UInt64, phase: StopPhaseTag, identity: ProcessIdentity) {
        guard var record = slots[identifier],
              case var .stopping(stopping) = record.slot,
              stopping.stopToken == stopToken,
              stopping.phase.tag == phase,
              stopping.instance.identity == identity
        else { return }

        let currentLiveness = stopping.instance.process.liveness()
        if currentLiveness == .exited {
            finishStoppingAsExited(identifier: identifier, stopping: stopping)
            return
        }
        let finished = advanceStopPhaseTick(
            identifier: identifier,
            stopToken: stopToken,
            identity: identity,
            currentLiveness: currentLiveness,
            stopping: &stopping
        )
        if finished { return }
        if stopping.instance.process.liveness() == .exited {
            finishStoppingAsExited(identifier: identifier, stopping: stopping)
            return
        }
        record.slot = .stopping(stopping)
        slots[identifier] = record
        syncDerivedState()
    }

    func finishStoppingAsExited(identifier: String, stopping: StoppingState) {
        stopping.retryTask?.cancel()
        completeOwnedExit(
            identifier: identifier,
            instance: stopping.instance,
            exitOutcome: stopping.exitOutcome,
            reason: stopping.reason,
            pendingStart: stopping.pendingStart
        )
    }

    func reduceStopTimedOut(identifier: String, stopToken: UInt64, phase: StopPhaseTag, identity: ProcessIdentity) {
        guard var record = slots[identifier],
              case let .stopping(stopping) = record.slot,
              stopping.stopToken == stopToken,
              stopping.phase.tag == phase,
              stopping.instance.identity == identity
        else { return }

        if stopping.instance.process.liveness() == .exited {
            finishStoppingAsExited(identifier: identifier, stopping: stopping)
            return
        }
        stopping.retryTask?.cancel()
        Self.diagLog.error("Module \(Self.moduleLogToken(identifier)) pid \(Int(identity.pid)) stop remained unresolved after bounded retries")
        record.slot = .stopUnresolved(
            UnresolvedState(
                instance: stopping.instance,
                quitSentAt: stopping.quitSentAt,
                exitOutcome: stopping.exitOutcome,
                reason: stopping.reason,
                pendingStart: stopping.pendingStart,
                diskChanged: stopping.diskChanged
            )
        )
        slots[identifier] = record
        syncDerivedState()
    }
}
