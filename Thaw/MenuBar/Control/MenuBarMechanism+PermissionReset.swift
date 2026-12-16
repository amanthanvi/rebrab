//
//  MenuBarMechanism+PermissionReset.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// Why the shared journal could not be read during permission reset.
nonisolated enum UnreadableJournalKind: Equatable, Sendable {
    case quarantined
    case corrupt
    case newerVersion
    case unreadable
}

/// Outcome of checking and restoring this build's Per-app hides before revoking picked-file grants.
nonisolated enum PerAppPermissionResetResult: Equatable, Sendable {
    case nothingToRestore
    case restored(bundleIDs: [String], replayedCount: Int)
    case deferredWithoutGrant(bundleIDs: [String])
    case deferredUnreadableJournal(UnreadableJournalKind)
    case blockedByCoexistence(bundleIDs: [String])
    case blockedByUnreadableJournal(UnreadableJournalKind, detail: String)
    case restoreFailed(detail: String)
    case verificationFailed(unresolved: [String])
}

extension MenuBarMechanism {
    /// Independent reasons Rebrab stood down from writing or hiding. Ordered by display precedence.
    enum StandDownCause: Hashable, Sendable {
        case resettingPermissions
        case restoringOriginalLayout
        case restoringPerAppHides
        case accessibilityRevoked
        case coexistence
        case custom(String)

        var precedence: Int {
            switch self {
            case .resettingPermissions: 0
            case .restoringOriginalLayout: 1
            case .restoringPerAppHides: 2
            case .accessibilityRevoked: 3
            case .coexistence: 4
            case .custom: 5
            }
        }

        /// The cause's fixed name, safe for public logs; a custom cause's own text stays out.
        var logToken: String {
            switch self {
            case .resettingPermissions: "resetting-permissions"
            case .restoringOriginalLayout: "restoring-original-layout"
            case .restoringPerAppHides: "restoring-per-app-hides"
            case .accessibilityRevoked: "accessibility-revoked"
            case .coexistence: "coexistence"
            case .custom: "custom"
            }
        }
    }

    func hasStandDown(_ cause: StandDownCause) -> Bool {
        activeStandDowns[cause] != nil
    }

    /// Stops writing and drops the assertion for a keyed cause. Per-app hides stay journaled.
    func standDown(cause: StandDownCause, reason: String) {
        guard activeStandDowns[cause] != reason else { return }
        activeStandDowns[cause] = reason
        standDownSignal.isRaised = true
        advanceAppleRevision()
        coexistenceSignal.isRaised = activeStandDowns[.coexistence] != nil
        standard.stop()
        diagLog.warning("Standing down: cause=\(cause.logToken)")
        onStateChange?()
    }

    /// Ends a single keyed stand-down cause without disturbing other active causes.
    func resume(cause: StandDownCause) {
        guard activeStandDowns.removeValue(forKey: cause) != nil else { return }
        standDownSignal.isRaised = !activeStandDowns.isEmpty
        coexistenceSignal.isRaised = activeStandDowns[.coexistence] != nil
        if activeStandDowns.isEmpty {
            diagLog.info("Resuming menu bar control")
        }
        onStateChange?()
    }

    func resumeCustomStandDowns() {
        let customCauses = activeStandDowns.keys.filter {
            if case .custom = $0 { return true }
            return false
        }
        guard !customCauses.isEmpty else { return }
        for cause in customCauses {
            activeStandDowns.removeValue(forKey: cause)
        }
        standDownSignal.isRaised = !activeStandDowns.isEmpty
        if activeStandDowns.isEmpty {
            diagLog.info("Resuming menu bar control")
        }
        onStateChange?()
    }

    /// Whether grant file panels may open right now: blocked during exclusive maintenance or permission reset.
    func canRequestGrant(
        exclusiveOperation: MenuBarControlSession.ExclusiveOperation? = MenuBarControlSession.shared.activeExclusiveOperation
    ) -> Bool {
        exclusiveOperation == nil && !hasStandDown(.resettingPermissions)
    }

    /// Shows the single-file panel for target and stores the bookmark unless a permission reset began
    /// while the panel was open. Returns whether it was granted.
    @discardableResult
    func requestGrant(
        _ target: GrantTarget,
        exclusiveOperation: @escaping @MainActor () -> MenuBarControlSession.ExclusiveOperation? = {
            MenuBarControlSession.shared.activeExclusiveOperation
        },
        runPicker: @MainActor (GrantTarget, GrantStore, () -> Bool) throws -> URL = { target, store, shouldStore in
            try GrantPanel.run(for: target, store: store, shouldStore: shouldStore)
        }
    ) -> Bool {
        guard isLiveSystemAllowed, canRequestGrant(exclusiveOperation: exclusiveOperation()) else { return false }
        let generationBefore = permissionResetGeneration
        let shouldStore: @MainActor () -> Bool = {
            self.permissionResetGeneration == generationBefore
                && self.canRequestGrant(exclusiveOperation: exclusiveOperation())
        }
        do {
            _ = try runPicker(target, control.grants, shouldStore)
            guard shouldStore() else { return false }
            let state = control.grants.reactivate(target)
            if state.isUsableForWrites { noteRestoredGrant(target) }
            diagLog.info("Grant for \(target.logToken): usable=\(state.isUsableForWrites)")
            onStateChange?()
            return state.isUsableForWrites
        } catch {
            diagLog.info("Grant for \(target.logToken) not given: \(DiagnosticLogger.errorCode(error))")
            return false
        }
    }

    func notePermissionResetBegan() {
        permissionResetGeneration &+= 1
    }

    func noteGrantsRevoked() {
        grantsRevocationGeneration &+= 1
    }

    func clearLapsedGrants() {
        lapsedGrants.removeAll()
    }

    /// Revokes both picked-file grants off the main actor under `grants.lock`, then clears lapsed state.
    func revokePickedFileGrants() async throws {
        let grants = control.grants
        try await Task.detached(priority: .userInitiated) {
            try grants.revokeAll()
        }.value
        clearLapsedGrants()
        noteGrantsRevoked()
        onStateChange?()
    }

    /// Checks and restores this build's eligible Per-app hides under a single `journal.lock` hold.
    ///
    /// Lock order is strictly `journal.lock` -> `grants.lock` -> `cache`.
    /// Coexistence is evaluated live inside `journal.lock` right at the write boundary, and journal
    /// inspection is read-only so a corrupt journal is never moved aside while another manager runs.
    func restorePerAppHidesForPermissionReset(
        isCoexistenceActive: @escaping @Sendable () -> Bool,
        hasTrackedGrantOverride: Bool? = nil
    ) async throws -> PerAppPermissionResetResult {
        let control = control
        let isLive = isLiveSystemAllowed
        let isTrackedLapsed = lapsedGrants.contains(.tracked)
        let testingScope = TestingWriteScope.locations

        let result = try await Task.detached(priority: .userInitiated) {
            try Self.restorePerAppHidesLocked(
                control: control,
                isLive: isLive,
                isTrackedLapsed: isTrackedLapsed,
                isCoexistenceActive: isCoexistenceActive,
                testingScope: testingScope,
                hasTrackedGrantOverride: hasTrackedGrantOverride
            )
        }.value

        if case let .restored(bundleIDs, _) = result {
            perAppHidden.subtract(bundleIDs)
            noteJournalChanged()
            MenuBarAllowState.invalidate()
        }
        return result
    }

    nonisolated static func restorePerAppHidesLocked(
        control: MenuBarController,
        isLive: Bool,
        isTrackedLapsed: Bool,
        isCoexistenceActive: @escaping @Sendable () -> Bool,
        testingScope: Set<String>?,
        hasTrackedGrantOverride: Bool?
    ) throws -> PerAppPermissionResetResult {
        try control.journal.lock.withLock {
            let hasTrackedGrant = resolveTrackedGrantForReset(
                control: control,
                isLive: isLive,
                isTrackedLapsed: isTrackedLapsed,
                override: hasTrackedGrantOverride
            )
            let journal: Journal
            switch inspectJournalForReset(control: control, hasTrackedGrant: hasTrackedGrant) {
            case let .loaded(loaded):
                journal = loaded
            case let .stopped(result):
                return result
            }
            let eligible = eligiblePerAppHidesForReset(in: journal, testingScope: testingScope)
            let appleItems = testingScope == nil ? journal.appleHides.keys.map(AppleMenuItems.recoveryID) : []
            let all = eligible.union(appleItems).sorted()
            guard !all.isEmpty else { return .nothingToRestore }
            guard hasTrackedGrant else { return .deferredWithoutGrant(bundleIDs: all) }
            // Re-read coexistence right at the write boundary under `journal.lock` and on every retry/write.
            guard !isCoexistenceActive() else { return .blockedByCoexistence(bundleIDs: all) }
            if !appleItems.isEmpty {
                let restored = try control.reconcileAppleItems(hiding: []) {
                    if isCoexistenceActive() { throw CoexistenceAbortDuringRestore() }
                }
                guard restored.failures.isEmpty, try control.journal.load().appleHides.isEmpty else {
                    return .verificationFailed(unresolved: appleItems.sorted())
                }
                if eligible.isEmpty { return .restored(bundleIDs: all, replayedCount: appleItems.count) }
            }
            let result = try replayAndVerifyPerAppHidesLocked(
                control: control,
                eligible: eligible,
                isCoexistenceActive: isCoexistenceActive
            )
            if case let .restored(_, count) = result {
                return .restored(bundleIDs: all, replayedCount: count + appleItems.count)
            }
            return result
        }
    }

    private nonisolated enum JournalLoadStep {
        case loaded(Journal)
        case stopped(PerAppPermissionResetResult)
    }

    private nonisolated static func resolveTrackedGrantForReset(
        control: MenuBarController,
        isLive: Bool,
        isTrackedLapsed: Bool,
        override: Bool?
    ) -> Bool {
        if let override { return override }
        guard isLive, !isTrackedLapsed else { return false }
        guard control.requiresGrants else { return true }
        return control.grants.activate(.tracked).isUsableForWrites
    }

    private nonisolated static func inspectJournalForReset(
        control: MenuBarController,
        hasTrackedGrant: Bool
    ) -> JournalLoadStep {
        // Read-only inspection never renames or quarantines a corrupt journal during coexistence.
        switch control.journal.inspectLocked() {
        case let .loaded(journal):
            return .loaded(journal)
        case let .pendingQuarantine(path):
            return .stopped(
                hasTrackedGrant
                    ? .blockedByUnreadableJournal(.quarantined, detail: path)
                    : .deferredUnreadableJournal(.quarantined)
            )
        case let .newerVersion(version):
            return .stopped(
                hasTrackedGrant
                    ? .blockedByUnreadableJournal(.newerVersion, detail: "journal version \(version)")
                    : .deferredUnreadableJournal(.newerVersion)
            )
        case let .corrupt(detail):
            return .stopped(
                hasTrackedGrant
                    ? .blockedByUnreadableJournal(.corrupt, detail: detail)
                    : .deferredUnreadableJournal(.corrupt)
            )
        case let .unreadable(detail):
            return .stopped(
                hasTrackedGrant
                    ? .blockedByUnreadableJournal(.unreadable, detail: detail)
                    : .deferredUnreadableJournal(.unreadable)
            )
        }
    }

    private nonisolated static func eligiblePerAppHidesForReset(
        in journal: Journal,
        testingScope: Set<String>?
    ) -> Set<String> {
        let rebrabHides = Set(MenuBarAllowState.rebrabHides(in: journal).keys)
        guard let testingScope else { return rebrabHides }
        return TestingWriteScope.$locations.withValue(testingScope) {
            TestingWriteScope.allowedHides(rebrabHides)
        }
    }

    private nonisolated struct CoexistenceAbortDuringRestore: Error {}

    private nonisolated static func replayAndVerifyPerAppHidesLocked(
        control: MenuBarController,
        eligible: Set<String>,
        isCoexistenceActive: @escaping @Sendable () -> Bool
    ) throws -> PerAppPermissionResetResult {
        do {
            let checkCoexistence: () throws -> Void = {
                if isCoexistenceActive() { throw CoexistenceAbortDuringRestore() }
            }
            let outcome = try control.withAccess(.tracked) {
                try checkCoexistence()
                return try control.allowance.restore(
                    force: false,
                    only: eligible,
                    beforeWrite: checkCoexistence
                )
            }
            let afterJournal = try control.journal.load()
            let afterTracked = try control.withAccess(.tracked) {
                try control.allowance.read()
            }
            let unresolved = unresolvedPerAppHidesAfterReset(
                eligible: eligible,
                outcome: outcome,
                afterJournal: afterJournal,
                afterTracked: afterTracked
            )
            guard unresolved.isEmpty else {
                return .verificationFailed(unresolved: unresolved)
            }
            return .restored(bundleIDs: eligible.sorted(), replayedCount: outcome.replayed.count)
        } catch is CoexistenceAbortDuringRestore {
            return .blockedByCoexistence(bundleIDs: eligible.sorted())
        } catch let error as LockError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .restoreFailed(detail: "\(error)")
        }
    }

    /// Pure postcondition check verifying zero eligible Per-app hides remain unresolved after restore.
    nonisolated static func unresolvedPerAppHidesAfterReset(
        eligible: Set<String>,
        outcome: AppAllowanceStore.RestoreOutcome,
        afterJournal: Journal,
        afterTracked: TrackedApplications
    ) -> [String] {
        var unresolved = eligible.intersection(outcome.keptInJournal)
        let stillHidesInJournal = eligible.intersection(Set(MenuBarAllowState.rebrabHides(in: afterJournal).keys))
        unresolved.formUnion(stillHidesInJournal)
        for bundleID in outcome.replayed.map(\.key) + outcome.alreadyRestored
            where afterTracked.isAllowed(bundleID: bundleID) != true
        {
            unresolved.insert(bundleID)
        }
        // Every eligible hide must no longer read back as false (nil is allowed only when removed from trackedApplications).
        for bundleID in eligible where afterTracked.isAllowed(bundleID: bundleID) == false {
            unresolved.insert(bundleID)
        }
        return unresolved.sorted()
    }
}

extension GrantTarget {
    /// The target's fixed name, safe for public logs.
    nonisolated var logToken: String { rawValue }
}
