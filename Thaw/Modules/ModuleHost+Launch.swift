//
//  ModuleHost+Launch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ModuleHost {
    nonisolated static func bundledModulesDirectory(appBundle: URL = Bundle.main.bundleURL) -> URL {
        appBundle.appending(path: "Contents/Library/Modules")
    }

    func isEnabled(_ identifier: String) -> Bool { enabledIdentifiers.contains(identifier) }
    func isEnabled(_ module: ModuleIdentifier) -> Bool { isEnabled(module.rawValue) }
    func url(ofModule module: ModuleIdentifier) -> URL? { url(ofModule: module.rawValue) }

    /// Rereads the Modules folder and launches every enabled launchable idle module.
    func startAll() async {
        refresh()
        guard hostPhase == .active else { return }
        for (identifier, bundle) in installed where bundle.verdict == .launch && isEnabled(identifier) {
            let slot = slots[identifier]?.slot ?? .idle(outcome: .initial, restartTask: nil, notice: nil)
            guard case let .idle(outcome, _, _) = slot else { continue }
            switch outcome {
            case .initial, .stopped, .launchFailed:
                await requestStart(identifier: identifier, showWindow: false, enableIfNeeded: false)
            case .refused, .restarting, .gaveUp:
                break
            }
        }
    }

    /// Opens a module's window, persisting `enabled` across all non-shutting-down states (Closure 4).
    func openWindow(of module: ModuleIdentifier) async {
        await openWindow(ofIdentifier: module.rawValue)
    }

    /// Opens a module's window by stable identifier. This is the only way the app or the settings process starts a module
    /// that carries an Open, so every Open goes through the crash-restart branch (#441).
    func openWindow(ofIdentifier identifier: String) async {
        if let url = url(ofModule: identifier), forwards(.open(url)) {
            return
        }
        guard remote() == nil else { return }
        await requestStart(identifier: identifier, showWindow: true, enableIfNeeded: true)
    }

    func requestStart(
        identifier: String,
        showWindow: Bool,
        enableIfNeeded: Bool
    ) async {
        guard hostPhase == .active else { return }
        let deadline = environment.monotonicNow() + .seconds(environment.launchCallerTimeout)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let waiter = OnceWaiter(continuation, deadline: deadline)
            transition(
                identifier,
                on: .startRequested(
                    foreground: showWindow ? ForegroundRequest(deadline: deadline) : nil,
                    enableIfNeeded: enableIfNeeded,
                    waiters: [waiter]
                )
            )
        }
    }

    // MARK: Start & Launch Reducers

    func reduceStartRequested(
        identifier: String,
        foreground: ForegroundRequest?,
        enableIfNeeded: Bool,
        waiters: [OnceWaiter]
    ) {
        guard hostPhase == .active else {
            waiters.forEach { $0.resume() }
            return
        }
        if enableIfNeeded {
            persistEnabled(true, identifier: identifier)
        }
        let now = environment.monotonicNow()
        let activeWaiters = partitionActiveLaunchWaiters(waiters, at: now)
        let request = foreground?.active(at: now)
        if foreground != nil, attachForegroundToScheduledRestart(identifier: identifier, request: request) {
            activeWaiters.forEach { $0.resume() }
            return
        }
        var record = ensureSlotRecord(for: identifier)
        switch record.slot {
        case let .idle(_, restartTask, _):
            restartTask?.cancel()
            reduceStartFromIdle(
                identifier: identifier,
                record: &record,
                foreground: request,
                waiters: activeWaiters
            )
        case let .launching(attempt):
            mergeStartIntoLaunching(identifier: identifier, record: &record, attempt: attempt, foreground: request, waiters: activeWaiters)
        case .running:
            guard let request else {
                activeWaiters.forEach { $0.resume() }
                return
            }
            beginGuardedReopen(identifier: identifier, request: request, waiters: activeWaiters)
        case var .stopping(stopping):
            stopping.pendingStart = (stopping.pendingStart ?? PendingStart()).adding(request)
            commitPendingStart(.stopping(stopping), identifier: identifier, record: &record, waiters: activeWaiters)
        case var .stopUnresolved(unresolved):
            unresolved.pendingStart = (unresolved.pendingStart ?? PendingStart()).adding(request)
            commitPendingStart(.stopUnresolved(unresolved), identifier: identifier, record: &record, waiters: activeWaiters)
        }
    }

    private func mergeStartIntoLaunching(
        identifier: String,
        record: inout SlotRecord,
        attempt existing: LaunchAttempt,
        foreground: ForegroundRequest?,
        waiters: [OnceWaiter]
    ) {
        var attempt = existing
        if attempt.cancelRequested {
            attempt.pendingStart = (attempt.pendingStart ?? PendingStart()).adding(foreground)
            commitPendingStart(.launching(attempt), identifier: identifier, record: &record, waiters: waiters)
            return
        }
        if let foreground {
            attempt.foreground = attempt.foreground?.merging(foreground) ?? foreground
            attempt.reopenWaiters.append(contentsOf: waiters)
        } else {
            attempt.waiters.append(contentsOf: waiters)
        }
        if launchCallerWake(for: attempt) < launchCallerWake(for: existing) {
            rearmLaunchCallerTimer(identifier: identifier, record: &record, attempt: &attempt)
        } else {
            commitLaunchAttempt(identifier: identifier, record: &record, attempt: attempt)
        }
    }

    private func commitPendingStart(
        _ slot: ModuleSlot,
        identifier: String,
        record: inout SlotRecord,
        waiters: [OnceWaiter]
    ) {
        record.slot = slot
        slots[identifier] = record
        syncDerivedState()
        waiters.forEach { $0.resume() }
    }

    func reduceStartFromIdle(
        identifier: String,
        record: inout SlotRecord,
        foreground: ForegroundRequest?,
        waiters: [OnceWaiter]
    ) {
        guard let bundle = installed[identifier] else {
            syncDerivedState()
            waiters.forEach { $0.resume() }
            return
        }
        guard bundle.verdict == .launch else {
            Self.diagLog.info("Module \(Self.moduleLogToken(identifier)) not launched: \(bundle.verdict.logToken)")
            record.slot = .idle(outcome: .refused(bundle.verdict), restartTask: nil, notice: nil)
            record.roleGeneration = nextGeneration()
            slots[identifier] = record
            syncDerivedState()
            waiters.forEach { $0.resume() }
            return
        }
        let callerDeadline = environment.monotonicNow() + .seconds(environment.launchCallerTimeout)
        let opToken = nextOpToken()
        var attempt = makeLaunchAttempt(
            opToken: opToken,
            bundle: bundle,
            identifier: identifier,
            foreground: foreground,
            waiters: waiters,
            callerDeadline: callerDeadline
        )
        armPreflightAndCallerTimer(for: &attempt, identifier: identifier, bundle: bundle)
        record.slot = .launching(attempt)
        slots[identifier] = record
        syncDerivedState()
    }

    private func makeLaunchAttempt(
        opToken: UInt64,
        bundle: InstalledBundle,
        identifier: String,
        foreground: ForegroundRequest?,
        waiters: [OnceWaiter],
        callerDeadline: ContinuousClock.Instant
    ) -> LaunchAttempt {
        LaunchAttempt(
            opToken: opToken,
            catalogRevision: bundle.revision,
            canonicalURL: bundle.canonicalURL,
            identifier: identifier,
            manifest: bundle.manifest,
            foreground: foreground,
            phase: .preflighting,
            cancelRequested: false,
            cancelOutcome: .stopped,
            cancelReason: .userDisable,
            timedOutForCallers: false,
            pendingStart: nil,
            callerDeadline: callerDeadline,
            operationTask: nil,
            callerTimerTask: nil,
            pollTask: nil,
            waiters: foreground == nil ? waiters : [],
            reopenWaiters: foreground == nil ? [] : waiters,
            diskChanged: false
        )
    }

    private func armPreflightAndCallerTimer(
        for attempt: inout LaunchAttempt,
        identifier: String,
        bundle: InstalledBundle
    ) {
        let opToken = attempt.opToken
        let verifyBundle = environment.verifyBundleBeforeLaunch
        let targetURL = bundle.canonicalURL
        attempt.operationTask = Task { @MainActor [weak self] in
            let check = await verifyBundle(targetURL)
            self?.transition(identifier, on: .preflightCompleted(opToken: opToken, check: check))
        }
        attempt.callerTimerTask = armLaunchCallerTimer(identifier: identifier, attempt: attempt)
    }

    func reducePreflightCompleted(
        identifier: String,
        opToken: UInt64,
        check: PreLaunchBundleCheck
    ) {
        guard var record = slots[identifier],
              case var .launching(attempt) = record.slot,
              attempt.opToken == opToken,
              case .preflighting = attempt.phase
        else { return }

        if attempt.cancelRequested || hostPhase != .active {
            finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: .stopped, notice: nil)
            return
        }
        guard isCurrentPreSpawnCandidate(identifier: identifier, attempt: attempt) else {
            finishStalePreflight(identifier: identifier, record: &record, attempt: attempt)
            return
        }
        guard environment.monotonicNow() < attempt.callerDeadline else {
            finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: .launchFailed, notice: nil)
            return
        }
        guard let teamID = validatedPreflightTeam(check: check, attempt: attempt) else {
            refusePreflight(identifier: identifier, record: &record, attempt: attempt, check: check)
            return
        }
        let canonicalURL = check.canonicalURL ?? attempt.canonicalURL
        enqueueQueuedSpawn(identifier: identifier, record: &record, attempt: &attempt, canonicalURL: canonicalURL, teamID: teamID)
    }

    private func validatedPreflightTeam(
        check: PreLaunchBundleCheck,
        attempt: LaunchAttempt
    ) -> String? {
        guard check.verdict == .launch,
              let verifiedManifest = check.manifest,
              let teamID = check.teamID,
              verifiedManifest == attempt.manifest
        else { return nil }
        return teamID
    }

    private func refusePreflight(
        identifier: String,
        record: inout SlotRecord,
        attempt: LaunchAttempt,
        check: PreLaunchBundleCheck
    ) {
        let verdict: ModuleLaunchVerdict = check.verdict == .launch ? .untrusted : check.verdict
        Self.diagLog.error("Module \(Self.moduleLogToken(identifier)) failed pre-launch verification: \(verdict.logToken)")
        if var bundle = installed[identifier], bundle.revision == attempt.catalogRevision {
            bundle.verdict = verdict
            bundle.revision = nextCatalogRevision()
            installed[identifier] = bundle
        }
        record.roleGeneration = nextGeneration()
        finishLaunchingToIdle(identifier: identifier, record: &record, attempt: attempt, outcome: .refused(verdict), notice: nil)
    }
}
