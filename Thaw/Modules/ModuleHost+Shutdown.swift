//
//  ModuleHost+Shutdown.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ModuleHost {
    /// Single exact-exit cleanup & handover path shared by process exit, stop ticks, timeouts, and Retry Stop (Amendment 4).
    func completeOwnedExit(
        identifier: String,
        instance: OwnedInstance,
        exitOutcome: IdleOutcome,
        reason: StopReason,
        pendingStart: PendingStart?
    ) {
        stopExitWatch(for: instance.identity)
        var record = ensureSlotRecord(for: identifier)
        record.slot = .idle(outcome: exitOutcome, restartTask: nil, notice: nil)
        slots[identifier] = record
        refreshIfPathWithheld(instance.canonicalURL)
        syncDerivedState()

        let suppressedByFailure: Bool = if case .refused = exitOutcome { true } else { false }
        guard hostPhase == .active, !suppressedByFailure else { return }

        // Sol B4 / Carbon 4 / Sol B2: derive handover from latest admitted candidate + enabled intent, expiring stale foreground intent.
        let shouldAutoHandover = (reason == .bundleReplaced || reason == .bundleRemoved) && isEnabled(identifier)
        dispatchHandoverIfEligible(identifier: identifier, pendingStart: pendingStart, shouldAutoHandover: shouldAutoHandover)
    }

    func reduceProcessExited(identifier: String, identity: ProcessIdentity) {
        guard var record = slots[identifier] else { return }
        switch record.slot {
        case .idle:
            break
        case let .launching(attempt):
            guard case let .verifying(instance, _, _) = attempt.phase, instance.identity == identity else { return }
            stopExitWatch(for: identity)
            attempt.operationTask?.cancel()
            cancelAttemptTimersAndResumeWaiters(attempt)
            reportQuit(instance)
            applyCrashRestartPolicy(identifier: identifier, record: &record, frozenURL: instance.canonicalURL)
            carryForegroundToScheduledRestart(identifier: identifier, request: attempt.foreground)
        case let .running(running):
            guard running.instance.identity == identity else { return }
            reduceRunningExit(identifier: identifier, record: &record, running: running)
        case let .stopping(stopping):
            guard stopping.instance.identity == identity else { return }
            stopping.retryTask?.cancel()
            completeOwnedExit(
                identifier: identifier,
                instance: stopping.instance,
                exitOutcome: stopping.exitOutcome,
                reason: stopping.reason,
                pendingStart: stopping.pendingStart
            )
        case let .stopUnresolved(unresolved):
            guard unresolved.instance.identity == identity else { return }
            completeOwnedExit(
                identifier: identifier,
                instance: unresolved.instance,
                exitOutcome: unresolved.exitOutcome,
                reason: unresolved.reason,
                pendingStart: unresolved.pendingStart
            )
        }
    }

    /// The exit watch heard a running module quit: the crash policy decides, and an Open still in reopen preflight keeps
    /// its foreground request through the restart, as an exit found at the reopen's own send does
    /// (handleExitedBeforeReopen), so the window shows once the module is back (#441).
    private func reduceRunningExit(identifier: String, record: inout SlotRecord, running: RunningState) {
        stopExitWatch(for: running.instance.identity)
        running.pendingReopen?.task?.cancel()
        running.pendingReopen?.timerTask?.cancel()
        let reopenWaiters = running.pendingReopen?.waiters ?? []
        reportQuit(running.instance)
        applyCrashRestartPolicy(identifier: identifier, record: &record, frozenURL: running.instance.canonicalURL)
        carryForegroundToScheduledRestart(
            identifier: identifier,
            request: running.pendingReopen.map { ForegroundRequest(deadline: $0.deadline) }
        )
        reopenWaiters.forEach { $0.resume() }
    }

    /// After a crash, an Open's foreground request that is still live joins the restart the crash policy just scheduled,
    /// so the window shows once the module is back: from reopen preflight (#441) or from a launch (#454). An expired
    /// request, or none, carries nothing, and a policy that gave up has no restart to join.
    func carryForegroundToScheduledRestart(identifier: String, request: ForegroundRequest?) {
        guard let request = request?.active(at: environment.monotonicNow()) else { return }
        _ = attachForegroundToScheduledRestart(identifier: identifier, request: request)
    }

    /// Handles Open during a crash-policy restart. An expired request leaves the restart unchanged.
    func attachForegroundToScheduledRestart(identifier: String, request: ForegroundRequest?) -> Bool {
        guard var record = slots[identifier],
              case let .idle(.restarting(token, existing), task, notice) = record.slot
        else { return false }
        guard let request else { return true }
        let foreground = existing?.merging(request) ?? request
        record.slot = .idle(outcome: .restarting(opToken: token, foreground: foreground), restartTask: task, notice: notice)
        slots[identifier] = record
        return true
    }

    func reduceRestartTimerFired(identifier: String, opToken: UInt64) {
        guard var record = slots[identifier],
              case let .idle(.restarting(activeToken, request), _, _) = record.slot,
              activeToken == opToken,
              hostPhase == .active,
              isEnabled(identifier),
              installed[identifier]?.verdict == .launch
        else { return }
        reduceStartFromIdle(
            identifier: identifier,
            record: &record,
            foreground: request?.active(at: environment.monotonicNow()),
            waiters: []
        )
    }

    func reduceHostQuitPrepared(identifier: String) {
        guard var record = slots[identifier] else { return }
        switch record.slot {
        case let .idle(.restarting, restartTask, _):
            restartTask?.cancel()
            record.slot = .idle(outcome: .stopped, restartTask: nil, notice: nil)
            slots[identifier] = record
            syncDerivedState()
        case .idle:
            break
        case let .launching(attempt):
            cancelLaunchingForHostQuit(identifier: identifier, record: &record, attempt: attempt)
        case var .running(running):
            running.pendingReopen?.task?.cancel()
            running.pendingReopen?.timerTask?.cancel()
            let reopenWaiters = running.pendingReopen?.waiters ?? []
            running.pendingReopen = nil
            record.slot = .running(running)
            slots[identifier] = record
            reopenWaiters.forEach { $0.resume() }
        case var .stopping(stopping):
            stopping.pendingStart = nil
            stopping.isExplicitRetry = false
            stopping.retryAcceptedQuitAt = nil
            stopping.retryTask?.cancel()
            stopping.retryTask = nil
            stopping.stopToken = nextOpToken()
            stopping.phase = .automatic(deadline: environment.monotonicNow())
            record.slot = .stopping(stopping)
            slots[identifier] = record
        case var .stopUnresolved(unresolved):
            unresolved.pendingStart = nil
            record.slot = .stopUnresolved(unresolved)
            slots[identifier] = record
        }
    }

    private func cancelLaunchingForHostQuit(
        identifier: String,
        record: inout SlotRecord,
        attempt existing: LaunchAttempt
    ) {
        var attempt = existing
        let waiters = attempt.waiters + attempt.reopenWaiters
        attempt.waiters = []
        attempt.reopenWaiters = []
        attempt.foreground = nil
        switch attempt.phase {
        case .preflighting, .queuedSpawn:
            attempt.operationTask?.cancel()
            attempt.callerTimerTask?.cancel()
            record.slot = .idle(outcome: .stopped, restartTask: nil, notice: nil)
            slots[identifier] = record
            syncDerivedState()
        case .spawning:
            attempt.cancelRequested = true
            attempt.cancelOutcome = .stopped
            attempt.cancelReason = .hostShutdown
            attempt.pendingStart = nil
            attempt.callerTimerTask?.cancel()
            attempt.callerTimerTask = nil
            record.slot = .launching(attempt)
            slots[identifier] = record
            syncDerivedState()
        case .verifying:
            // Sol B5: retain the owned verifying process without sending polite quit yet so
            // `hostQuitting` is always announced BEFORE `reduceHostShutdown()` stops any process.
            attempt.operationTask?.cancel()
            attempt.callerTimerTask?.cancel()
            attempt.pollTask?.cancel()
            attempt.operationTask = nil
            attempt.callerTimerTask = nil
            attempt.pollTask = nil
            attempt.cancelRequested = true
            attempt.cancelOutcome = .stopped
            attempt.cancelReason = .hostShutdown
            attempt.pendingStart = nil
            record.slot = .launching(attempt)
            slots[identifier] = record
            syncDerivedState()
        }
        waiters.forEach { $0.resume() }
    }

    func reduceHostShutdown() {
        for identifier in Array(slots.keys) {
            guard var record = slots[identifier] else { continue }
            switch record.slot {
            case .idle, .launching, .running:
                transition(identifier, on: .stopRequested(reason: .hostShutdown))
            case var .stopping(stopping):
                stopping.pendingStart = nil
                stopping.isExplicitRetry = false
                stopping.retryAcceptedQuitAt = nil
                stopping.retryTask?.cancel()
                stopping.retryTask = nil
                stopping.stopToken = nextOpToken()
                stopping.phase = .automatic(deadline: environment.monotonicNow())
                // Amendment 4: route shutdown through the same quit accounting (send only if `quitSentAt == nil`).
                if stopping.quitSentAt == nil,
                   stopping.instance.process.liveness() == .alive,
                   stopping.instance.process.requestTermination()
                {
                    stopping.quitSentAt = environment.now()
                }
                record.slot = .stopping(stopping)
                slots[identifier] = record
            case let .stopUnresolved(unresolved):
                var nextQuitSentAt = unresolved.quitSentAt
                if nextQuitSentAt == nil,
                   unresolved.instance.process.liveness() == .alive,
                   unresolved.instance.process.requestTermination()
                {
                    nextQuitSentAt = environment.now()
                }
                record.slot = .stopUnresolved(
                    UnresolvedState(
                        instance: unresolved.instance,
                        quitSentAt: nextQuitSentAt,
                        exitOutcome: unresolved.exitOutcome,
                        reason: .hostShutdown,
                        pendingStart: nil,
                        diskChanged: unresolved.diskChanged
                    )
                )
                slots[identifier] = record
            }
        }
        setHostPhaseStopped()
        syncDerivedState()
    }

    // MARK: Exit Watches, Quit Reporting & Crash Policy

    func armExitWatch(for instance: OwnedInstance) {
        let identity = instance.identity
        guard exitWatches[identity] == nil else { return }
        guard instance.process.hasOwnedAttribution,
              instance.process.identity == identity,
              instance.process.matchesOwner(canonicalURL: instance.canonicalURL, identifier: instance.identifier)
        else {
            Self.reportOwnershipInvariantViolation(
                "Refused armExitWatch for unowned or owner-mismatched process pid=\(instance.process.pid)"
            )
            return
        }
        let token = UUID()
        let stop = environment.watchExit(instance.process) { [weak self] in
            guard let self, self.exitWatches[identity]?.token == token else { return }
            Task { @MainActor [weak self] in
                await self?.moduleDidTerminate(identity: identity)
            }
        }
        exitWatches[identity] = ExitWatch(token: token, stop: stop)
    }

    func stopExitWatch(for identity: ProcessIdentity) {
        exitWatches.removeValue(forKey: identity)?.stop()
    }

    func reportQuit(_ instance: OwnedInstance) {
        let bundleID = instance.manifest.bundleIdentifier
        onModuleQuit?(bundleID)
        ProfileSwitchAnnouncer.moduleQuit(bundleIdentifier: bundleID)
    }

    func applyCrashRestartPolicy(identifier: String, record: inout SlotRecord, frozenURL: URL? = nil) {
        if hostPhase != .active {
            record.slot = .idle(outcome: .stopped, restartTask: nil, notice: nil)
            slots[identifier] = record
            syncDerivedState()
            return
        }
        let now = environment.now()
        record.crashes.append(now)
        record.roleGeneration = nextGeneration()
        switch restartPolicy.decision(crashes: record.crashes, now: now) {
        case .stop:
            Self.diagLog.error("Module \(Self.moduleLogToken(identifier)) keeps quitting; not restarting it")
            record.slot = .idle(outcome: .gaveUp, restartTask: nil, notice: nil)
            slots[identifier] = record
            if let frozenURL { refreshIfPathWithheld(frozenURL) }
            syncDerivedState()
        case let .restart(after: delay):
            let opToken = nextOpToken()
            let waitFn = environment.wait
            let task = Task { @MainActor [weak self] in
                await waitFn(delay)
                guard !Task.isCancelled else { return }
                self?.transition(identifier, on: .restartTimerFired(opToken: opToken))
            }
            record.slot = .idle(outcome: .restarting(opToken: opToken), restartTask: task, notice: nil)
            slots[identifier] = record
            if let frozenURL { refreshIfPathWithheld(frozenURL) }
            syncDerivedState()
        }
    }
}
