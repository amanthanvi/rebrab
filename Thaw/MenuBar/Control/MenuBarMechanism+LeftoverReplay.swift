//
//  MenuBarMechanism+LeftoverReplay.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import Observation
import NotchCore
import os

/// The replay worker rejects a write after the hiding mode or concealment plan changes.
nonisolated struct LeftoverReplayVersion: Equatable, Sendable {
    var mode: HidingBackendMode?
    var generation: UInt64 = 0
}

nonisolated struct LeftoverReplayInputs: Equatable {
    var mode: HidingBackendMode
    var kept: Set<String>
}

@MainActor
struct LeftoverReplayState {
    var pending = false
    var task: Task<String?, Never>?
    var trustRecheck: Task<Void, Never>?
    var recheckID: UUID?
    var pausedInputs: LeftoverReplayInputs?
    var retryNotBefore: ContinuousClock.Instant?
    var failureBackoff: Duration = .seconds(1)
    var yieldedForApply = false
    /// Journaled apps the last replay pass's read of the tracked list did not show (#442). Work for them is not owed
    /// until a pass shows them again, so neither an apply nor a watch read starts a pass for them ahead of the backoff.
    var absentFromLastRead: Set<String> = []
    var failure: String?
    var recheckSleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var keepProvider: (@MainActor () -> Set<String>)?
    let version = OSAllocatedUnfairLock(initialState: LeftoverReplayVersion())
    // A successful assertion changes the replay version while still belonging to the same
    // Apple handoff. A new layout, mode or overlapping apply invalidates both.
    let appleRevision = OSAllocatedUnfairLock(initialState: UInt64(0))
    /// Final Standard restoration must win over any apply queued by ending presentations.
    var endingStandard = false
    var standardSwitchPassStarted = false
    /// A temporary reveal may finish before the next AX walk. A confirmed switch
    /// in this session can be re-hidden until its assignment or consent changes.
    var verifiedStandardItems: Set<AppleMenuSwitch> = []
    var standardLocks: Set<AppleMenuSwitch> = []
}

extension MenuBarMechanism {
    var pendingLeftoverPerAppReplay: Bool { leftoverReplay.pending }

    func invalidateLeftoverReplayPlan(includingApple: Bool = true) {
        if includingApple { advanceAppleRevision() }
        leftoverReplay.version.withLock { $0.generation &+= 1 }
    }

    func updateLeftoverReplayMode(_ mode: HidingBackendMode) {
        advanceAppleRevision()
        leftoverReplay.version.withLock {
            $0.mode = mode
            $0.generation &+= 1
        }
    }

    /// The section controller coalesces anything that changed while waiting into another apply.
    func waitForReplayWhilePlanIsCurrent() async -> Bool {
        guard leftoverReplay.task != nil else { return true }
        let version = leftoverReplay.version
        let revision = version.withLock { $0.generation }
        while let replay = leftoverReplay.task { _ = await replay.value }
        return version.withLock { $0.generation == revision }
    }

    func replayLeftoverPerAppHides(keeping kept: Set<String>) async -> String? {
        await reserveLeftoverReplay(keeping: { kept })?.value
    }

    @discardableResult
    func reservePendingLeftoverReplay(keeping: (@MainActor () -> Set<String>)? = nil) -> Task<String?, Never>? {
        if let task = leftoverReplay.task { return task }
        guard leftoverReplay.pending, !leftoverReplay.yieldedForApply, standDownReason == nil,
              isAccessibilityTrusted(), let provider = keeping ?? leftoverReplay.keepProvider
        else { return nil }
        if let deadline = leftoverReplay.retryNotBefore, deadline > .now,
           replayInputs(keeping: provider) == leftoverReplay.pausedInputs
        {
            let tracked = control.journal.peek()?.tracked ?? [:]
            if !hasUnconfirmedSwitches(in: tracked), !owesPlanReconciliation(tracked, keeping: provider) { return nil }
        }
        return reserveLeftoverReplay(keeping: provider)
    }

    /// An unconfirmed intent for an app the last pass's read showed. One for an app that read did not show is kept in the
    /// journal but is not owed (#442): a pass can't write it, and one per apply or watch read would take the journal lock
    /// and read the list each time to learn that again. The pass the backoff ends reads the list, and an app it shows is owed again.
    private func hasUnconfirmedSwitches(in tracked: [String: JournalEntry]) -> Bool {
        let scope = ownerScope(for: tracked.keys)
        return tracked.contains { scope.allows($0.key) && !leftoverReplay.absentFromLastRead.contains($0.key) && $0.value.unconfirmedWrite != nil }
    }

    /// A confirmed-on switch the current Per-app plan hides: the switch-off is still owed even with no unconfirmed
    /// intent (a refused re-hide rolls back to the confirmed entry), so neither backoff nor a cached lapse holds it.
    private func owesPlanReconciliation(_ tracked: [String: JournalEntry], keeping provider: (@MainActor () -> Set<String>)?) -> Bool {
        let scope = ownerScope(for: tracked.keys)
        // Redundant for the answer (replayKept below scopes the hides), but it keeps replayKept from logging a refusal per
        // out-of-scope app on every reservation inside the backoff.
        let confirmedOn = Set(tracked.filter {
            scope.allows($0.key) && !leftoverReplay.absentFromLastRead.contains($0.key)
                && $0.value.unconfirmedWrite == nil && $0.value.lastWritten == .bool(true)
        }.keys)
        guard mode == .perApp, !confirmedOn.isEmpty else { return false }
        let inputs = replayInputs(keeping: provider)
        return !replayKept(LeftoverReplayInputs(mode: inputs.mode, kept: inputs.kept.intersection(confirmedOn))).isEmpty
    }

    /// What replay keeps hidden. Per-app switches those apps off, so a Debug write scope limits them as it limits
    /// the ordinary apply's hides (TestingWriteScope).
    private func replayKept(_ inputs: LeftoverReplayInputs) -> Set<String> {
        inputs.mode == .perApp ? TestingWriteScope.allowedHides(inputs.kept) : inputs.kept
    }

    func reserveLeftoverReplayForApply(_ plan: HidingPlan) {
        let provider: @MainActor () -> Set<String> = leftoverReplay.keepProvider ?? { plan.hiddenApps }
        reservePendingLeftoverReplay(keeping: provider)
    }

    func claimReplayYieldForApply() {
        guard leftoverReplay.yieldedForApply else { return }
        cancelReplayRecheck()
    }

    private func cancelReplayRecheck() {
        leftoverReplay.trustRecheck?.cancel()
        leftoverReplay.trustRecheck = nil
        leftoverReplay.recheckID = nil
    }

    func resumeReplayAfterApply() {
        guard leftoverReplay.yieldedForApply else { return }
        claimReplayYieldForApply()
        leftoverReplay.yieldedForApply = false
        if isAccessibilityTrusted() { reservePendingLeftoverReplay() } else { scheduleReplayRecheck() }
    }

    private func replayWaitsForTrust() -> String {
        leftoverReplay.retryNotBefore = nil
        scheduleReplayRecheck()
        return Self.accessibilityMissingReason
    }

    private func scheduleReplayRecheck(releasingYield: Bool = false) {
        if leftoverReplay.trustRecheck == nil {
            let sleep = leftoverReplay.recheckSleep
            let recheckID = UUID()
            leftoverReplay.recheckID = recheckID
            leftoverReplay.trustRecheck = Task { @MainActor [weak self] in
                let slept = (try? await sleep(AccessibilityTrustSignal.settle)) != nil
                guard let self, leftoverReplay.recheckID == recheckID else { return }
                leftoverReplay.trustRecheck = nil
                leftoverReplay.recheckID = nil
                guard slept, !Task.isCancelled else { return }
                if releasingYield {
                    resumeReplayAfterApply()
                } else {
                    reservePendingLeftoverReplay()
                }
            }
        }
    }

    /// Registers the task before returning to the caller. A queued apply can already await it.
    func reserveLeftoverReplay(keeping kept: @escaping @MainActor () -> Set<String>) -> Task<String?, Never>? {
        guard isLiveSystemAllowed else { return nil }
        leftoverReplay.keepProvider = kept
        invalidateLeftoverReplayPlan(includingApple: false)
        if let task = leftoverReplay.task { return task }
        leftoverReplay.pending = true
        let task = Task<String?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer { leftoverReplay.task = nil }
            return await runSerializedLeftoverReplay()
        }
        leftoverReplay.task = task
        return task
    }

    private func runSerializedLeftoverReplay() async -> String? {
        var changedPlans = 0
        while !Task.isCancelled {
            guard let tracked = journal?.tracked else { return journalProblem }
            guard holdsEntriesToReplay(tracked) else { return completeLeftoverReplay(keeping: []) }
            guard isAccessibilityTrusted() else { return replayWaitsForTrust() }
            guard standDownReason == nil else { return standDownReason }
            let owed = hasUnconfirmedSwitches(in: tracked) || owesPlanReconciliation(tracked, keeping: leftoverReplay.keepProvider)
            guard replayGrantIsUsable(owed: owed) else { return reportReplayFailure(Self.trackedGrantMissing) }

            let result = await dispatchLeftoverReplayWorker()
            publishReplayOutcome(result.outcome, passStartedAt: result.hideSequence)
            if let refusal = replayRefusal(after: result.outcome) { return refusal }
            if result.outcome.failures.isEmpty, replayNeedsRetry(result.outcome, planChanged: result.planChanged) {
                changedPlans = result.planChanged ? changedPlans + 1 : 0
                if yieldReplayToApply(afterChanges: changedPlans) { return nil }
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            if result.outcome.stoodDown { return standDownReason }
            return result.outcome.failures.isEmpty ? completeLeftoverReplay(keeping: result.kept) : leftoverReplay.failure
        }
        return nil
    }

    /// Whether any journaled entry is this copy's to replay. Entries outside a Debug write scope aren't: alone they owe
    /// nothing, so they ask for no grant.
    private func holdsEntriesToReplay(_ tracked: [String: JournalEntry]) -> Bool {
        let scope = ownerScope(for: tracked.keys)
        return tracked.keys.contains(where: scope.allows)
    }

    private func replayRefusal(after outcome: PerAppOutcome) -> String? {
        guard isAccessibilityTrusted() else { return replayWaitsForTrust() }
        return outcome.accessLapsed ? reportReplayFailure(Self.trackedGrantMissing) : nil
    }

    /// Owed work (an unconfirmed intent or a pending reconciliation) probes the grant past a cached lapse.
    private func replayGrantIsUsable(owed: Bool) -> Bool {
        owed ? trackedReplayGrantIsUsable : grantState(.tracked).isUsableForWrites
    }

    private func publishReplayOutcome(_ outcome: PerAppOutcome, passStartedAt sequence: UInt64) {
        if outcome.readTrackedList { leftoverReplay.absentFromLastRead = outcome.absentFromList }
        if outcome.accessLapsed {
            noteAccessLapsed(.tracked)
        } else if outcome.verifiedSwitch, lapsedGrants.contains(.tracked) {
            noteRestoredGrant(.tracked)
        }
        publishExternalChangeOptOuts(outcome.leftAlone, passStartedAt: sequence)
        noteJournalChanged()
        if !outcome.failures.isEmpty {
            reportReplayFailure(outcome.failures.joined(separator: "; "))
        }
    }

    private func replayNeedsRetry(_ outcome: PerAppOutcome, planChanged: Bool) -> Bool {
        planChanged || outcome.revokedMidPass || (outcome.stoodDown && standDownReason == nil)
    }

    private func yieldReplayToApply(afterChanges changedPlans: Int) -> Bool {
        guard changedPlans >= 4 else { return false }
        leftoverReplay.yieldedForApply = true
        cancelReplayRecheck()
        scheduleReplayRecheck(releasingYield: true)
        onStateChange?()
        return true
    }

    private func completeLeftoverReplay(keeping kept: Set<String>) -> String? {
        guard let tracked = journal?.tracked else { return journalProblem }
        let standard = mode == .standard
        // Under a Debug write scope an app outside it is not this copy's to replay, so it leaves nothing pending.
        let scope = ownerScope(for: tracked.keys)
        leftoverReplay.pending = tracked.contains { bundleID, entry in
            scope.allows(bundleID) && (entry.unconfirmedWrite != nil || entry.isAtOriginal || (standard && kept.contains(bundleID)))
        }
        leftoverReplay.failure = nil
        if leftoverReplay.pending {
            pauseUnchangedReplay(minimum: .seconds(30))
        } else {
            leftoverReplay.retryNotBefore = nil
            leftoverReplay.failureBackoff = .seconds(1)
        }
        return nil
    }

    private func pauseUnchangedReplay(minimum: Duration = .seconds(1)) {
        let inputs = replayInputs(keeping: leftoverReplay.keepProvider)
        let interval = inputs == leftoverReplay.pausedInputs ? max(minimum, leftoverReplay.failureBackoff) : minimum
        leftoverReplay.pausedInputs = inputs
        leftoverReplay.retryNotBefore = ContinuousClock.now + interval
        leftoverReplay.failureBackoff = min(.seconds(300), interval * 2)
    }

    private func replayInputs(keeping provider: (@MainActor () -> Set<String>)?) -> LeftoverReplayInputs {
        let hidden = provider?() ?? []
        let mode = mode
        let kept = mode == .standard ? hidden.subtracting(standard.concealedBundleIDs) : hidden
        return LeftoverReplayInputs(mode: mode, kept: kept)
    }

    @discardableResult
    private func reportReplayFailure(_ problem: String) -> String {
        pauseUnchangedReplay()
        if leftoverReplay.failure != problem {
            leftoverReplay.failure = problem
            // The problem can name apps and carry raw errors, so the public log counts them (#420); the status shows them.
            let problemCount = problem.components(separatedBy: "; ").count
            diagLog.error("Leftover Per-app replay failed: \(problemCount) problem(s)")
            onStateChange?()
        }
        return problem
    }

    private func dispatchLeftoverReplayWorker() async -> (outcome: PerAppOutcome, planChanged: Bool, kept: Set<String>, hideSequence: UInt64) {
        let control = control
        let signal = standDownSignal
        let leavingPerApp = leavingPerAppSignal
        let isTrusted = isAccessibilityTrusted
        let currentMode = mode
        let hideSequence = explicitHideSequence
        let version = leftoverReplay.version
        let snapshot = version.withLock {
            $0.mode = currentMode
            return $0
        }
        // Layout edits invalidate the revision synchronously. Also observe the live inputs read by the plan.
        let inputs = withObservationTracking {
            replayInputs(keeping: leftoverReplay.keepProvider)
        } onChange: {
            version.withLock { $0.generation &+= 1 }
        }
        let kept = replayKept(inputs)
        let ownerScope = journaledOwnerScope
        let authorizeTrust = LiveAccessibilityTrust.makeUnderLockGuard(isTrusted: isTrusted)
        let outcome = await Task.detached(priority: .userInitiated) {
            Self.replayPass(
                keeping: kept,
                applyProtectedPlan: currentMode == .perApp,
                control: control,
                ownerScope: ownerScope,
                isStoodDown: { signal.isRaised || currentMode == .perApp && leavingPerApp.isRaised },
                isTrusted: isTrusted,
                authorizeBeforeWrite: {
                    guard !signal.isRaised, currentMode != .perApp || !leavingPerApp.isRaised else { throw LeftoverReplayRefusal.stoodDown }
                    try authorizeTrust()
                    guard version.withLock({ $0 == snapshot }) else { throw LeftoverReplayRefusal.planChanged }
                },
                planIsCurrent: { version.withLock { $0 == snapshot } && isTrusted() && !signal.isRaised }
            )
        }.value
        // A change after the last candidate was skipped also needs a new keep-list.
        return (outcome, outcome.replayPlanChanged || version.withLock { $0 != snapshot }, kept, hideSequence)
    }
}
