//
//  MaintenanceTools+PermissionReset.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarControl
import MenuBarModel

extension MaintenanceTools {
    static let resettingPermissionsReason = String(
        localized: "Resetting permissions. \(Constants.displayName) won't hide or move items until it quits or relaunches."
    )

    /// Dependencies for the ordered Reset Permissions workflow so tests can drive every step deterministically.
    @MainActor
    struct PermissionResetEnvironment {
        var session: MenuBarControlSession
        var mechanism: MenuBarMechanism
        var bundleIdentifier: String
        var drainRepairLane: @MainActor () async throws -> RepairLane.Hold?
        var releaseRepairLane: @MainActor (RepairLane.Hold) -> Void
        var isMoveInFlight: @MainActor () -> Bool
        var isCoexistenceActiveNow: @Sendable () -> Bool
        var restorePerAppHides: @MainActor (_ isCoexistenceActive: @escaping @Sendable () -> Bool) async throws -> PerAppPermissionResetResult
        var revokeGrants: @MainActor () async throws -> Void
        var onGrantsRevoked: @MainActor () -> Void
        var clearLegacyDefaults: @MainActor () -> Void
        var loadPendingNotice: @MainActor () -> PendingPermissionResetNotice?
        var savePendingNotice: @MainActor (PendingPermissionResetNotice?) -> Void
        /// Logs the deferred notice by its count and whether the hidden-app record was unreadable, never by name.
        var logDeferredNotice: @MainActor (_ remainingCount: Int, _ unreadableJournal: Bool) -> Void
        var runTCCUtil: @MainActor ([String]) async throws -> Void
        var hasFullDiskAccess: @MainActor () -> Bool
        var displayNameForBundleID: @MainActor (String) -> String
        var sleep: @MainActor (Duration) async throws -> Void

        static func live(
            appState: AppState? = nil,
            session: MenuBarControlSession = .shared,
            mechanism: MenuBarMechanism = .shared,
            defaults: UserDefaults = Defaults.store
        ) -> PermissionResetEnvironment {
            let activeAppState = appState ?? session.appState
            let ownBundleID = Constants.bundleIdentifier
            let resetLog = DiagLog(category: "MaintenanceTools")
            return PermissionResetEnvironment(
                session: session,
                mechanism: mechanism,
                bundleIdentifier: ownBundleID,
                drainRepairLane: {
                    guard let repairs = activeAppState?.itemManager.repairs else { return nil }
                    return try await repairs.drainAndHoldForExclusiveMaintenance()
                },
                releaseRepairLane: { activeAppState?.itemManager.repairs.leave($0) },
                isMoveInFlight: { activeAppState?.itemManager.moveActivity.isInFlight ?? false },
                isCoexistenceActiveNow: MenuBarControlSession.liveCoexistenceCheck(
                    coexistenceSignal: mechanism.coexistenceSignal,
                    ownBundleID: ownBundleID
                ),
                restorePerAppHides: { try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: $0) },
                revokeGrants: { try await mechanism.revokePickedFileGrants() },
                onGrantsRevoked: {
                    activeAppState?.profileSync.disconnect()
                    activeAppState?.permissions.fullDiskAccess.refreshStatus()
                    activeAppState?.permissions.controlCenterAppList.refreshStatus()
                },
                clearLegacyDefaults: { removePickedFileGrants(from: defaults) },
                loadPendingNotice: { loadPendingPermissionResetNotice(from: defaults) },
                savePendingNotice: { savePendingPermissionResetNotice($0, to: defaults) },
                logDeferredNotice: { remainingCount, unreadableJournal in
                    resetLog.info(
                        "Reset Permissions: revoking grants with \(remainingCount) hidden app(s) remaining, unreadable record: \(unreadableJournal ? "yes" : "no"); persisted next-launch notice"
                    )
                },
                runTCCUtil: { try await MaintenanceTools.run(path: "/usr/bin/tccutil", arguments: $0) },
                hasFullDiskAccess: { GrantStore.hasFullDiskAccess },
                displayNameForBundleID: { bundleID in
                    if let item = AppleMenuItems.recoverySwitch(bundleID) { return AppleMenuItems.name(item) }
                    let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                    return NativeVisibilityRecoveryLaunch.displayName(forBundleID: bundleID, applicationURL: appURL)
                },
                sleep: { try await Task.sleep(for: $0) }
            )
        }
    }

    /// Runs the full ordered Reset Permissions sequence on `@MainActor`:
    /// 1. Claim exclusive maintenance gate, bump reset generation, stand down with `.resettingPermissions`, and stop resilience.
    /// 2. Drain `RepairLane` (without taking over active repairs) and any in-flight moves (throwing on cancellation).
    /// 3. Restore and verify eligible Per-app hides under one `journal.lock` hold with live write-boundary coexistence check.
    /// 4. Persist any still-hidden notice before revoking both picked-file grants (`GrantStore.revokeAll()`) and legacy defaults.
    /// 5. Reset TCC Accessibility and ScreenCapture for this build's bundle ID only (carrying any still-hidden notice on failure).
    /// 6. Return the user-facing completion summary (including any deferred hides or FDA notes).
    @MainActor
    static func resetAppPermissions(environment: PermissionResetEnvironment) async throws -> String {
        let session = environment.session
        let mechanism = environment.mechanism

        guard session.beginExclusiveOperation(.resettingPermissions) else {
            throw ToolError.maintenanceOperationInProgress
        }

        // Preserve any prior `.resettingPermissions` stand-down (e.g. from an earlier partial TCC failure)
        // so an early failure on retry never clears it or restarts resilience.
        let resetStandDownWasActive = mechanism.hasStandDown(.resettingPermissions)

        // Step 1: Bump reset generation (blocking any already-open picker from storing), stand down, and stop resilience.
        mechanism.notePermissionResetBegan()
        mechanism.standDown(cause: .resettingPermissions, reason: resettingPermissionsReason)
        session.stopResilience()

        let laneHold: RepairLane.Hold?
        let perAppResult: PerAppPermissionResetResult
        let deferredNotice: PendingPermissionResetNotice?
        do {
            laneHold = try await drainLaneAndMovesForReset(environment: environment)
            (perAppResult, deferredNotice) = try await restorePerAppHidesAndRevokeGrants(
                environment: environment,
                laneHold: laneHold
            )
        } catch {
            // A cancelled reset may be the only chance to restore a placement
            // that closed during maintenance. Never release a newer owner's slot.
            session.endExclusiveOperation(.resettingPermissions)
            await rollbackPermissionReset(
                session: session,
                mechanism: mechanism,
                preserveResetStandDown: resetStandDownWasActive
            )
            throw error
        }

        do {
            try await runTCCResetSteps(environment: environment, deferredNotice: deferredNotice)
        } catch {
            // Keep `.resettingPermissions` stand-down and any persisted still-hidden notice active after
            // a partial TCC failure, while releasing the lane hold and exclusive gate for safe retry.
            if let laneHold { environment.releaseRepairLane(laneHold) }
            session.endExclusiveOperation(.resettingPermissions)
            throw error
        }

        if let laneHold { environment.releaseRepairLane(laneHold) }
        // Success keeps the exclusive slot through termination.
        return permissionResetCompletionMessage(
            perAppResult: perAppResult,
            pendingNotice: deferredNotice,
            hasFullDiskAccess: environment.hasFullDiskAccess(),
            displayNameForBundleID: environment.displayNameForBundleID
        )
    }

    @MainActor
    private static func rollbackPermissionReset(
        session: MenuBarControlSession,
        mechanism: MenuBarMechanism,
        preserveResetStandDown: Bool
    ) async {
        // Check coexistence first so an intervening manager never flickers through nil.
        session.checkCoexistence()
        guard !preserveResetStandDown else { return }
        mechanism.resume(cause: .resettingPermissions)
        if let controller = session.controller, let appState = session.appState, mechanism.isLiveSystemAllowed {
            session.startResilience(controller: controller, appState: appState)
        }
        if mechanism.standDownReason == nil {
            await session.resumeControl()
        }
    }

    @MainActor
    private static func drainLaneAndMovesForReset(
        environment: PermissionResetEnvironment
    ) async throws -> RepairLane.Hold? {
        let laneHold = try await environment.drainRepairLane()
        do {
            while environment.isMoveInFlight() {
                try Task.checkCancellation()
                try await environment.sleep(.milliseconds(50))
            }
        } catch {
            if let laneHold { environment.releaseRepairLane(laneHold) }
            throw error
        }
        return laneHold
    }

    @MainActor
    private static func restorePerAppHidesAndRevokeGrants(
        environment: PermissionResetEnvironment,
        laneHold: RepairLane.Hold?
    ) async throws -> (PerAppPermissionResetResult, PendingPermissionResetNotice?) {
        let priorPendingNotice = environment.loadPendingNotice()
        var mutatedPendingNotice = false
        do {
            let perAppResult = try await environment.restorePerAppHides(environment.isCoexistenceActiveNow)
            try validatePerAppResetResult(perAppResult)
            let effectiveNotice = reconciledPendingPermissionResetNotice(
                prior: priorPendingNotice,
                perAppResult: perAppResult,
                displayNameForBundleID: environment.displayNameForBundleID
            )
            if effectiveNotice != priorPendingNotice {
                // Persist before revoking anything so an immediate quit or partial TCC failure never drops the list.
                environment.savePendingNotice(effectiveNotice)
                mutatedPendingNotice = true
            }
            if let effectiveNotice,
               pendingPermissionResetNotice(
                   for: perAppResult,
                   displayNameForBundleID: environment.displayNameForBundleID
               ) != nil
            {
                environment.logDeferredNotice(effectiveNotice.allRemainingHiddenAppNames.count, effectiveNotice.unreadableJournal)
            }
            do {
                try await environment.revokeGrants()
            } catch {
                if mutatedPendingNotice {
                    environment.savePendingNotice(priorPendingNotice)
                }
                throw ToolError.grantRevocationFailed(error.localizedDescription)
            }
            environment.onGrantsRevoked()
            environment.clearLegacyDefaults()
            return (perAppResult, effectiveNotice)
        } catch {
            if let laneHold { environment.releaseRepairLane(laneHold) }
            throw error
        }
    }

    private nonisolated static func validatePerAppResetResult(_ result: PerAppPermissionResetResult) throws {
        switch result {
        case .nothingToRestore, .restored, .deferredWithoutGrant, .deferredUnreadableJournal:
            return
        case let .blockedByCoexistence(bundleIDs):
            throw ToolError.perAppRestoreBlockedByCoexistence(bundleIDs)
        case let .blockedByUnreadableJournal(kind, detail):
            throw ToolError.perAppRestoreBlockedByJournal(kind, detail)
        case let .restoreFailed(detail):
            throw ToolError.perAppRestoreFailed(detail)
        case let .verificationFailed(unresolved):
            throw ToolError.perAppRestoreVerificationFailed(unresolved)
        }
    }

    @MainActor
    private static func runTCCResetSteps(
        environment: PermissionResetEnvironment,
        deferredNotice: PendingPermissionResetNotice?
    ) async throws {
        let deferredText = deferredNotice.map(deferredNoticeText(for:))
        for arguments in permissionResetArguments(bundleID: environment.bundleIdentifier) {
            do {
                try await environment.runTCCUtil(arguments)
            } catch {
                throw ToolError.tccResetFailed(error.localizedDescription, deferredNotice: deferredText)
            }
        }
    }

    /// Formats the completion message shown after Reset Permissions finishes.
    @MainActor
    static func permissionResetCompletionMessage(
        perAppResult: PerAppPermissionResetResult,
        pendingNotice: PendingPermissionResetNotice? = nil,
        hasFullDiskAccess: Bool,
        displayNameForBundleID: (String) -> String
    ) -> String {
        var parts = [String(localized: "Permissions cleared. Quitting…")]
        let notice = pendingNotice
            ?? pendingPermissionResetNotice(for: perAppResult, displayNameForBundleID: displayNameForBundleID)
        if let notice {
            parts.append(deferredNoticeText(for: notice))
        }
        if hasFullDiskAccess {
            parts.append(
                String(
                    localized: "Access to the menu bar files continues through Full Disk Access until you turn it off in System Settings \(Constants.menuArrow) Privacy & Security \(Constants.menuArrow) Full Disk Access."
                )
            )
        }
        return parts.joined(separator: " ")
    }
}
