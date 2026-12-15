//
//  ModuleHost+LaunchVerification.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawModuleKit

extension ModuleHost {
    func reduceLaunchReturned(identifier: String, opToken: UInt64, process rawProcess: LaunchedProcess) {
        guard var record = slots[identifier],
              case var .launching(attempt) = record.slot,
              attempt.opToken == opToken,
              case let .spawning(verifiedCanonicalURL, teamID) = attempt.phase
        else { return }

        // Ordered single-sample classification (Amendment 2): exited-at-launch -> unowned/collision -> owned.
        if rawProcess.pid <= 0 || rawProcess.liveness() == .exited {
            if !attempt.cancelRequested,
               hostPhase == .active,
               rawProcess.matches(attempt.manifest, atCanonicalURL: verifiedCanonicalURL),
               let exitedInstance = bindOwnedLaunch(rawProcess, canonicalURL: verifiedCanonicalURL, identifier: identifier, manifest: attempt.manifest)
            {
                handleEarlyLaunchExit(identifier: identifier, record: &record, attempt: attempt, instance: exitedInstance)
                return
            }
            finishExitedOrFailedSpawn(identifier: identifier, record: &record, attempt: attempt)
            return
        }
        guard let instance = bindOwnedLaunch(rawProcess, canonicalURL: verifiedCanonicalURL, identifier: identifier, manifest: attempt.manifest) else {
            Self.diagLog.error("Module \(Self.moduleLogToken(identifier)) pid \(Int(rawProcess.pid)) has unknown or colliding ownership; refusing")
            finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: .refused(.untrusted), notice: .unownedLaunchReturned(pid: rawProcess.pid))
            return
        }
        armExitWatch(for: instance)
        if stopCancelledOrExpiredSpawn(identifier: identifier, attempt: attempt, instance: instance) { return }
        guard instance.process.matches(attempt.manifest, atCanonicalURL: verifiedCanonicalURL) else {
            refuseMismatchedSpawnMetadata(identifier: identifier, attempt: attempt, instance: instance, canonicalURL: verifiedCanonicalURL)
            return
        }
        attempt.phase = .verifying(instance, teamID: teamID, isVerified: false)
        startVerificationTask(for: &attempt, identifier: identifier, instance: instance, verifiedCanonicalURL: verifiedCanonicalURL, teamID: teamID)
        record.slot = .launching(attempt)
        slots[identifier] = record
        syncDerivedState()
    }

    func reduceLaunchThrew(identifier: String, opToken: UInt64, error: any Error) {
        guard var record = slots[identifier],
              case let .launching(attempt) = record.slot,
              attempt.opToken == opToken,
              case .spawning = attempt.phase
        else { return }
        Self.diagLog.error("Module \(Self.moduleLogToken(identifier)) failed to launch: \(DiagnosticLogger.errorCode(error))")
        finishExitedOrFailedSpawn(identifier: identifier, record: &record, attempt: attempt)
    }

    private func bindOwnedLaunch(
        _ rawProcess: LaunchedProcess,
        canonicalURL: URL,
        identifier: String,
        manifest: ModuleManifest
    ) -> OwnedInstance? {
        guard rawProcess.ownership == .positivelyAttributed,
              let identity = rawProcess.identity,
              ownsIdentityInAnySlot(identity) == nil
        else { return nil }
        let bound = rawProcess.bindingOwner(canonicalURL: canonicalURL, identifier: identifier)
        return OwnedInstance(process: bound, canonicalURL: canonicalURL, manifest: manifest)
    }

    private func stopCancelledOrExpiredSpawn(identifier: String, attempt: LaunchAttempt, instance: OwnedInstance) -> Bool {
        guard attempt.cancelRequested || hostPhase != .active || environment.monotonicNow() >= attempt.callerDeadline else {
            return false
        }
        if hostPhase != .active {
            announceHostQuitIfNeeded()
        }
        let outcome: IdleOutcome = attempt.cancelRequested
            ? attempt.cancelOutcome
            : (hostPhase != .active ? .stopped : .launchFailed)
        let reason: StopReason = attempt.cancelRequested
            ? attempt.cancelReason
            : (hostPhase != .active ? .hostShutdown : .launchTimedOut)
        let pending = (hostPhase == .active && attempt.cancelRequested) ? attempt.pendingStart : nil
        cancelAttemptTimersAndResumeWaiters(attempt)
        enterStopping(
            identifier: identifier,
            instance: instance,
            quitSentAt: nil,
            isExplicitRetry: false,
            showUnresolvedWhileStopping: false,
            exitOutcome: outcome,
            reason: reason,
            pendingStart: pending,
            diskChanged: attempt.diskChanged
        )
        return true
    }

    private func refuseMismatchedSpawnMetadata(
        identifier: String,
        attempt: LaunchAttempt,
        instance: OwnedInstance,
        canonicalURL: URL
    ) {
        Self.diagLog.error("Module \(Self.moduleLogToken(identifier)) returned mismatched bundle metadata")
        if var bundle = installed[identifier], Self.sameCanonicalPlace(bundle.canonicalURL, canonicalURL) {
            bundle.verdict = .untrusted
            bundle.revision = nextCatalogRevision()
            installed[identifier] = bundle
        }
        cancelAttemptTimersAndResumeWaiters(attempt)
        enterStopping(
            identifier: identifier,
            instance: instance,
            quitSentAt: nil,
            isExplicitRetry: false,
            showUnresolvedWhileStopping: false,
            exitOutcome: .refused(.untrusted),
            reason: .verificationFailed,
            pendingStart: nil,
            diskChanged: attempt.diskChanged
        )
    }

    func reduceVerificationCompleted(
        identifier: String,
        opToken: UInt64,
        identity: ProcessIdentity,
        result: LaunchedProcessVerification
    ) {
        guard var record = slots[identifier],
              case var .launching(attempt) = record.slot,
              attempt.opToken == opToken,
              case let .verifying(instance, teamID, _) = attempt.phase,
              instance.identity == identity
        else { return }

        if stopIfCancelledOrExpiredDuringVerify(identifier: identifier, attempt: attempt, instance: instance) { return }

        switch result {
        case .verified:
            attempt.phase = .verifying(instance, teamID: teamID, isVerified: true)
            publishOrPollVerifiedLaunch(identifier: identifier, record: &record, attempt: attempt, instance: instance)
        case .processExited:
            handleEarlyLaunchExit(identifier: identifier, record: &record, attempt: attempt, instance: instance)
        case .livenessUnknown:
            scheduleLaunchLivenessPoll(identifier: identifier, record: &record, attempt: attempt, instance: instance)
        case let .untrusted(reason):
            refusePostLaunchVerification(identifier: identifier, attempt: attempt, instance: instance, reason: reason)
        }
    }

    func reduceLaunchLivenessPollTick(identifier: String, opToken: UInt64, identity: ProcessIdentity) {
        guard var record = slots[identifier],
              case var .launching(attempt) = record.slot,
              attempt.opToken == opToken,
              case let .verifying(instance, teamID, isVerified) = attempt.phase,
              instance.identity == identity
        else { return }

        if stopIfCancelledOrExpiredDuringVerify(identifier: identifier, attempt: attempt, instance: instance) { return }

        switch instance.process.liveness() {
        case .exited:
            handleEarlyLaunchExit(identifier: identifier, record: &record, attempt: attempt, instance: instance)
        case .unknown:
            scheduleLaunchLivenessPoll(identifier: identifier, record: &record, attempt: attempt, instance: instance)
        case .alive:
            if isVerified {
                publishVerifiedRunning(identifier: identifier, record: &record, attempt: attempt, instance: instance)
            } else {
                // Signature check had not yet completed when liveness was `.unknown`; re-run with frozen teamID.
                startVerificationTask(
                    for: &attempt,
                    identifier: identifier,
                    instance: instance,
                    verifiedCanonicalURL: instance.canonicalURL,
                    teamID: teamID
                )
                record.slot = .launching(attempt)
                slots[identifier] = record
                syncDerivedState()
            }
        }
    }

    // MARK: Shared Launch Helpers

    func startVerificationTask(
        for attempt: inout LaunchAttempt,
        identifier: String,
        instance: OwnedInstance,
        verifiedCanonicalURL: URL,
        teamID: String
    ) {
        let opToken = attempt.opToken
        let verifyProc = environment.verifyLaunchedProcess
        let bundleID = attempt.manifest.bundleIdentifier
        attempt.operationTask = Task { @MainActor [weak self] in
            let result = await verifyProc(instance.process, verifiedCanonicalURL, bundleID, teamID)
            self?.transition(
                identifier,
                on: .verificationCompleted(opToken: opToken, identity: instance.identity, result: result)
            )
        }
    }

    private func stopIfCancelledOrExpiredDuringVerify(
        identifier: String,
        attempt: LaunchAttempt,
        instance: OwnedInstance
    ) -> Bool {
        guard attempt.cancelRequested || hostPhase != .active || environment.monotonicNow() >= attempt.callerDeadline else {
            return false
        }
        if hostPhase != .active {
            announceHostQuitIfNeeded()
        }
        let outcome: IdleOutcome = hostPhase != .active
            ? .stopped
            : (attempt.cancelRequested ? attempt.cancelOutcome : .launchFailed)
        let reason: StopReason = outcome == .launchFailed ? .launchTimedOut : attempt.cancelReason
        cancelAttemptTimersAndResumeWaiters(attempt)
        enterStopping(
            identifier: identifier,
            instance: instance,
            quitSentAt: nil,
            isExplicitRetry: false,
            showUnresolvedWhileStopping: false,
            exitOutcome: outcome,
            reason: reason,
            pendingStart: hostPhase == .active ? attempt.pendingStart : nil,
            diskChanged: attempt.diskChanged
        )
        return true
    }

    private func refusePostLaunchVerification(
        identifier: String,
        attempt: LaunchAttempt,
        instance: OwnedInstance,
        reason: String
    ) {
        Self.diagLog.error("Module \(Self.moduleLogToken(identifier)) failed post-launch verification: \(Self.verificationRefusalLogToken(reason))")
        if var bundle = installed[identifier], Self.sameCanonicalPlace(bundle.canonicalURL, instance.canonicalURL) {
            bundle.verdict = .untrusted
            bundle.revision = nextCatalogRevision()
            installed[identifier] = bundle
        }
        cancelAttemptTimersAndResumeWaiters(attempt)
        enterStopping(
            identifier: identifier,
            instance: instance,
            quitSentAt: nil,
            isExplicitRetry: false,
            showUnresolvedWhileStopping: false,
            exitOutcome: .refused(.untrusted),
            reason: .verificationFailed,
            pendingStart: nil,
            diskChanged: attempt.diskChanged
        )
    }

    private func publishOrPollVerifiedLaunch(
        identifier: String,
        record: inout SlotRecord,
        attempt: LaunchAttempt,
        instance: OwnedInstance
    ) {
        switch instance.process.liveness() {
        case .alive:
            publishVerifiedRunning(identifier: identifier, record: &record, attempt: attempt, instance: instance)
        case .exited:
            handleEarlyLaunchExit(identifier: identifier, record: &record, attempt: attempt, instance: instance)
        case .unknown:
            scheduleLaunchLivenessPoll(identifier: identifier, record: &record, attempt: attempt, instance: instance)
        }
    }

    private func publishVerifiedRunning(
        identifier: String,
        record: inout SlotRecord,
        attempt: LaunchAttempt,
        instance: OwnedInstance
    ) {
        let foreground = attempt.foreground?.active(at: environment.monotonicNow())
        let reopenWaiters = attempt.reopenWaiters
        attempt.callerTimerTask?.cancel()
        attempt.pollTask?.cancel()
        attempt.waiters.forEach { $0.resume() }
        Self.diagLog.info("Module \(Self.moduleLogToken(identifier)) running as pid \(Int(instance.identity.pid))")
        let diskChanged = hasDiskBundleChanged(
            for: identifier,
            frozenURL: instance.canonicalURL,
            frozenManifest: instance.manifest
        )
        record.slot = .running(
            RunningState(instance: instance, pendingReopen: nil, notice: nil, diskChanged: diskChanged)
        )
        record.roleGeneration = nextGeneration()
        slots[identifier] = record
        syncDerivedState()
        // Amendment 3: merged foreground Open enters the exact same bounded, guarded reopen path!
        if let foreground {
            beginGuardedReopen(identifier: identifier, request: foreground, waiters: reopenWaiters)
        } else {
            reopenWaiters.forEach { $0.resume() }
        }
    }

    private func scheduleLaunchLivenessPoll(
        identifier: String,
        record: inout SlotRecord,
        attempt: LaunchAttempt,
        instance: OwnedInstance
    ) {
        var nextAttempt = attempt
        nextAttempt.pollTask?.cancel()
        let opToken = nextAttempt.opToken
        let pollDelay = environment.launchLivenessPollInterval
        let waitPoll = environment.waitForLaunchPoll
        nextAttempt.pollTask = Task { @MainActor [weak self] in
            await waitPoll(pollDelay)
            guard !Task.isCancelled else { return }
            self?.transition(identifier, on: .launchLivenessPollTick(opToken: opToken, identity: instance.identity))
        }
        record.slot = .launching(nextAttempt)
        slots[identifier] = record
        syncDerivedState()
    }

    /// Confirmed-dead early exit during launch: routes straight to crash policy WITHOUT ever entering `.running` (Ruling 4).
    /// An Open that started the launch keeps its window through the restart (#454).
    private func handleEarlyLaunchExit(
        identifier: String,
        record: inout SlotRecord,
        attempt: LaunchAttempt,
        instance: OwnedInstance
    ) {
        Self.diagLog.info("Module \(Self.moduleLogToken(identifier)) exited before launch completed")
        stopExitWatch(for: instance.identity)
        cancelAttemptTimersAndResumeWaiters(attempt)
        reportQuit(instance)
        applyCrashRestartPolicy(identifier: identifier, record: &record, frozenURL: instance.canonicalURL)
        carryForegroundToScheduledRestart(identifier: identifier, request: attempt.foreground)
    }
}
