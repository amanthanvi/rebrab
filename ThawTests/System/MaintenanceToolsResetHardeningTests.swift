//
//  MaintenanceToolsResetHardeningTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Synchronization
import Testing
@testable import Thaw

/// Hardening invariants for Reset Permissions: durable still-hidden notices, retry stand-down preservation,
/// non-takeover repair lane draining, write-boundary coexistence checks, and post-picker reset generation checks.
@Suite("Reset Permissions hardening", .serialized, .scratchDefaults)
struct MaintenanceToolsResetHardeningTests {
    @MainActor
    private static func waitUntil(timeout: Duration, condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    private static func makeControl(
        preferences: any PreferenceStore = InMemoryPreferences(),
        requiresGrants: Bool = false
    ) throws -> (control: MenuBarController, root: URL, home: String) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reset-hardening-\(UUID().uuidString)", isDirectory: true)
        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        let homeDir = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
        let control = MenuBarController(
            stateDirectory: stateDir,
            journalURL: root.appendingPathComponent("journal.json"),
            preferences: preferences,
            home: homeDir.path,
            lock: MechanismLock.at(root.appendingPathComponent("mechanism.lock")),
            requiresGrants: requiresGrants,
            hasFullDiskAccess: { false }
        )
        return (control, root, homeDir.path)
    }

    private static func seedGrantFiles(in home: String) throws -> (table: URL, tracked: URL) {
        let table = URL(fileURLWithPath: GrantTarget.table.container(home: home).plistPath)
        let tracked = URL(fileURLWithPath: GrantTarget.tracked.container(home: home).plistPath)
        for file in [table, tracked] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("plist".utf8).write(to: file)
        }
        return (table, tracked)
    }

    @Test("Deferred hides persist a next-launch notice before revoke, log count only, survive immediate quit, and appear on tccutil failure")
    @MainActor
    func resetPermissionsPersistsPendingNoticeBeforeRevokeAndShowsOnNextLaunchAndOnTCCFailure() async throws {
        let (control, root, home) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try Self.seedGrantFiles(in: home)
        try control.grants.store(pickedURL: files.table, for: .table)
        try control.grants.store(pickedURL: files.tracked, for: .tracked)
        try control.journal.update { journal in
            journal.recordTrackedWrite(bundleID: "com.example.alpha", previous: true, written: false, temporary: false)
            journal.recordTrackedWrite(bundleID: "com.example.beta", previous: true, written: false, temporary: false)
        }

        let suiteName = ScratchDefaults.name("ResetDurableNotice")
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { ScratchDefaults.remove(suiteName) }

        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }

        var events = [String]()
        var loggedLines = [String]()
        var quitCalled = false
        var transientMessages = [String]()

        let env = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: { nil },
            releaseRepairLane: { _ in },
            isMoveInFlight: { false },
            isCoexistenceActiveNow: { false },
            restorePerAppHides: { isCoexistenceActive in
                try await mechanism.restorePerAppHidesForPermissionReset(
                    isCoexistenceActive: isCoexistenceActive,
                    hasTrackedGrantOverride: false
                )
            },
            revokeGrants: {
                #expect(
                    MaintenanceTools.loadPendingPermissionResetNotice(from: defaults) != nil,
                    "still-hidden notice must be persisted BEFORE grants are revoked"
                )
                events.append("revoke")
                try await mechanism.revokePickedFileGrants()
            },
            onGrantsRevoked: {},
            clearLegacyDefaults: { MaintenanceTools.removePickedFileGrants(from: defaults) },
            loadPendingNotice: { MaintenanceTools.loadPendingPermissionResetNotice(from: defaults) },
            savePendingNotice: { notice in
                if notice != nil { events.append("persistNotice") }
                MaintenanceTools.savePendingPermissionResetNotice(notice, to: defaults)
            },
            logDeferredNotice: { remainingCount, unreadableJournal in
                loggedLines.append("remaining=\(remainingCount) unreadable=\(unreadableJournal)")
            },
            runTCCUtil: { _ in events.append("tcc") },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { id in
                id == "com.example.alpha" ? "AlphaApp" : (id == "com.example.beta" ? "BetaApp" : id)
            },
            sleep: { _ in }
        )

        // 1. Exercise the actual ToolsTaskPerformer entry point with immediate quit.
        let performer = ToolsTaskPerformer(
            waitForMoves: {},
            resetSettings: { .done },
            rebuildSavedLayout: { LayoutBackups.Outcome(keysWritten: 0, sectionsChanged: 0, absent: 0, backupName: nil) },
            forgetStrandedRepairs: {},
            restartMenuBar: {},
            resetPermissions: { try await MaintenanceTools.resetAppPermissions(environment: env) },
            chooseReducedMode: {},
            openRecovery: {},
            writeItemList: { root },
            restoreBackup: { _ in LayoutBackups.Outcome(keysWritten: 0, sectionsChanged: 0, absent: 0, backupName: nil) },
            relaunch: {},
            quit: { quitCalled = true }
        )
        try await performer.perform(.run(.resetPermissions)) { event in
            if case let .message(text) = event { transientMessages.append(text) }
        }

        #expect(quitCalled)
        #expect(events.prefix(2) == ["persistNotice", "revoke"])
        #expect(transientMessages.first?.contains("AlphaApp") == true)
        #expect(loggedLines.count == 1)
        #expect(loggedLines[0].contains("2"), "log line must report the count")
        #expect(!loggedLines[0].contains("AlphaApp") && !loggedLines[0].contains("BetaApp"))
        #expect(!loggedLines[0].contains("com.example.alpha") && !loggedLines[0].contains("com.example.beta"))

        // 2. Next launch reads from a fresh UserDefaults instance; modal interruption keeps the notice,
        // and only explicit OK dismissal clears it. Exercise AppDelegate's real prepareLaunchPaths wiring.
        var alertBody: String?
        let nextLaunchDefaults = try #require(UserDefaults(suiteName: suiteName))
        let interrupted = MaintenanceTools.showPendingPermissionResetNoticeIfNeeded(defaults: nextLaunchDefaults) { _ in
            .abort
        }
        #expect(interrupted)
        #expect(
            MaintenanceTools.loadPendingPermissionResetNotice(from: nextLaunchDefaults) != nil,
            "modal interruption must not clear the persisted notice"
        )

        var launchHookSawAlert = false
        var sweeps = 0
        AppDelegate().prepareLaunchPaths(
            showConflictingAppWarning: {},
            pendingResetNoticeDefaults: nextLaunchDefaults,
            runPendingResetNoticeAlert: { alert in
                launchHookSawAlert = true
                #expect(MaintenanceTools.loadPendingPermissionResetNotice(from: nextLaunchDefaults) != nil)
                alertBody = alert.informativeText
                return .alertFirstButtonReturn
            },
            sweepHandoffs: { sweeps += 1 },
            startPermissionWatch: {}
        )
        #expect(launchHookSawAlert)
        #expect(sweeps == 1, "every launch path sweeps the Settings link's leftover handoff directories, never the real one in a test")
        #expect(alertBody?.contains("AlphaApp") == true && alertBody?.contains("BetaApp") == true)
        #expect(alertBody?.contains("Restore Missing Items") == true)
        #expect(MaintenanceTools.loadPendingPermissionResetNotice(from: nextLaunchDefaults) == nil, "OK dismissal clears the notice")
        #expect(!MaintenanceTools.showPendingPermissionResetNoticeIfNeeded(defaults: nextLaunchDefaults) { _ in .alertFirstButtonReturn })

        // 3. Partial tccutil failure also carries the still-hidden notice in the thrown error AND keeps it persisted.
        session.endExclusiveOperation(.resettingPermissions)
        mechanism.resume(cause: .resettingPermissions)
        var failingTCCEnv = env
        failingTCCEnv.runTCCUtil = { _ in
            throw MaintenanceTools.ToolError.commandFailed("tccutil", 1, "denied")
        }
        do {
            _ = try await MaintenanceTools.resetAppPermissions(environment: failingTCCEnv)
            Issue.record("expected tccResetFailed")
        } catch let error as MaintenanceTools.ToolError {
            let description = error.errorDescription ?? ""
            #expect(description.contains("AlphaApp") && description.contains("BetaApp"))
            #expect(description.contains("Restore Missing Items"))
        }
        let persistedAfterTCCFailure = MaintenanceTools.loadPendingPermissionResetNotice(from: defaults)
        #expect(persistedAfterTCCFailure == PendingPermissionResetNotice(
            hiddenAppNames: ["AlphaApp", "BetaApp"],
            unreadableJournal: false,
            hiddenBundleIDs: ["com.example.alpha", "com.example.beta"]
        ))

        // 4. A retry failing at grant revoke must restore the prior persisted notice unchanged.
        var revokeFailingEnv = failingTCCEnv
        revokeFailingEnv.restorePerAppHides = { _ in .deferredUnreadableJournal(.corrupt) }
        revokeFailingEnv.revokeGrants = { throw GrantStoreError.unlinkFailed(errno: EACCES) }
        await #expect(throws: MaintenanceTools.ToolError.self) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: revokeFailingEnv)
        }
        #expect(
            MaintenanceTools.loadPendingPermissionResetNotice(from: defaults) == persistedAfterTCCFailure,
            "grant revoke failure must restore the prior notice"
        )

        // 5. A retry finding an unreadable journal must KEEP the prior names (merging, never erasing them)
        // and carry them in a subsequent tccutil failure; logging stays count-only with zero names.
        loggedLines.removeAll()
        var unreadableRetryEnv = failingTCCEnv
        unreadableRetryEnv.restorePerAppHides = { _ in .deferredUnreadableJournal(.corrupt) }
        do {
            _ = try await MaintenanceTools.resetAppPermissions(environment: unreadableRetryEnv)
            Issue.record("expected tccResetFailed")
        } catch let error as MaintenanceTools.ToolError {
            let description = error.errorDescription ?? ""
            #expect(description.contains("AlphaApp") && description.contains("BetaApp"))
            #expect(description.contains("couldn't be read"))
        }
        let afterUnreadable = MaintenanceTools.loadPendingPermissionResetNotice(from: defaults)
        #expect(afterUnreadable?.hiddenAppNames == ["AlphaApp", "BetaApp"])
        #expect(afterUnreadable?.unreadableJournal == true)
        #expect(loggedLines.count == 1)
        #expect(!loggedLines[0].contains("AlphaApp") && !loggedLines[0].contains("BetaApp"))

        // 5b. A deferred-without-grant retry returning only a subset (e.g. after journal lost AlphaApp)
        // must merge by bundle ID and NEVER drop prior names or the unreadableJournal flag.
        var subsetDeferredRetryEnv = failingTCCEnv
        subsetDeferredRetryEnv.restorePerAppHides = { _ in .deferredWithoutGrant(bundleIDs: ["com.example.beta"]) }
        await #expect(throws: MaintenanceTools.ToolError.self) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: subsetDeferredRetryEnv)
        }
        let afterSubsetDeferred = MaintenanceTools.loadPendingPermissionResetNotice(from: defaults)
        #expect(afterSubsetDeferred?.hiddenBundleIDs == ["com.example.alpha", "com.example.beta"])
        #expect(afterSubsetDeferred?.hiddenAppNames == ["AlphaApp", "BetaApp"])
        #expect(afterSubsetDeferred?.unreadableJournal == true)

        // 6. A retry returning `.nothingToRestore` (no verification evidence) must NOT shrink the notice
        // and must still carry the persisted notice into a tccutil failure.
        var emptyRetryEnv = failingTCCEnv
        emptyRetryEnv.restorePerAppHides = { _ in .nothingToRestore }
        do {
            _ = try await MaintenanceTools.resetAppPermissions(environment: emptyRetryEnv)
            Issue.record("expected tccResetFailed")
        } catch let error as MaintenanceTools.ToolError {
            let description = error.errorDescription ?? ""
            #expect(description.contains("AlphaApp") && description.contains("BetaApp"))
        }
        #expect(MaintenanceTools.loadPendingPermissionResetNotice(from: defaults) == afterSubsetDeferred)

        // 7. A retry that verifies restoring AlphaApp removes ONLY AlphaApp and preserves BOTH BetaApp
        // and the earlier unreadableJournal warning. Even after BetaApp is verified restored too,
        // unreadableJournal stays set until the person dismisses the notice.
        var partialRestoreEnv = failingTCCEnv
        partialRestoreEnv.restorePerAppHides = { _ in .restored(bundleIDs: ["com.example.alpha"], replayedCount: 1) }
        await #expect(throws: MaintenanceTools.ToolError.self) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: partialRestoreEnv)
        }
        let afterPartialRestore = MaintenanceTools.loadPendingPermissionResetNotice(from: defaults)
        #expect(afterPartialRestore?.hiddenBundleIDs == ["com.example.beta"])
        #expect(afterPartialRestore?.hiddenAppNames == ["BetaApp"])
        #expect(afterPartialRestore?.unreadableJournal == true, "restoring a named app must not clear an earlier unreadable-journal warning")

        var completeRestoreEnv = env
        completeRestoreEnv.restorePerAppHides = { _ in .restored(bundleIDs: ["com.example.beta"], replayedCount: 1) }
        _ = try await MaintenanceTools.resetAppPermissions(environment: completeRestoreEnv)
        let afterRestoringWithPriorUnreadable = MaintenanceTools.loadPendingPermissionResetNotice(from: defaults)
        #expect(afterRestoringWithPriorUnreadable != nil)
        #expect(afterRestoringWithPriorUnreadable?.unreadableJournal == true)

        // 8. Readable-only all-restored retry: even when every named app is verified restored and
        // unreadableJournal is false, the notice stays persisted until explicit OK dismissal.
        session.endExclusiveOperation(.resettingPermissions)
        mechanism.resume(cause: .resettingPermissions)
        MaintenanceTools.savePendingPermissionResetNotice(
            PendingPermissionResetNotice(
                hiddenAppNames: ["AlphaApp", "BetaApp"],
                unreadableJournal: false,
                hiddenBundleIDs: ["com.example.alpha", "com.example.beta"]
            ),
            to: defaults
        )
        var fullCleanRestoreEnv = env
        fullCleanRestoreEnv.restorePerAppHides = { _ in
            .restored(bundleIDs: ["com.example.alpha", "com.example.beta"], replayedCount: 2)
        }
        let completionText = try await MaintenanceTools.resetAppPermissions(environment: fullCleanRestoreEnv)
        let afterAllRestored = try #require(
            MaintenanceTools.loadPendingPermissionResetNotice(from: defaults),
            "persisted notice must stay until explicit user dismissal even after all apps are verified restored"
        )
        #expect(afterAllRestored.allRemainingHiddenAppNames.isEmpty)
        #expect(afterAllRestored.verifiedRestoredAppNames == ["AlphaApp", "BetaApp"])
        #expect(completionText.contains("AlphaApp") && completionText.contains("BetaApp"))
        let interruptedRestored = MaintenanceTools.showPendingPermissionResetNoticeIfNeeded(defaults: defaults) { _ in .abort }
        #expect(interruptedRestored)
        #expect(MaintenanceTools.loadPendingPermissionResetNotice(from: defaults) != nil)
        var restoredAlertTitle: String?
        var restoredAlertBody: String?
        let dismissedRestored = MaintenanceTools.showPendingPermissionResetNoticeIfNeeded(defaults: defaults) { alert in
            restoredAlertTitle = alert.messageText
            restoredAlertBody = alert.informativeText
            return .alertFirstButtonReturn
        }
        #expect(dismissedRestored)
        #expect(restoredAlertTitle?.contains("Restored") == true)
        #expect(restoredAlertBody?.contains("AlphaApp") == true && restoredAlertBody?.contains("BetaApp") == true)
        #expect(MaintenanceTools.loadPendingPermissionResetNotice(from: defaults) == nil)
    }

    @Test("Notice reconciliation merges and prunes strictly by bundle ID, preserving shared display names and legacy rows")
    @MainActor
    func noticeReconciliationKeysByBundleIDAndPreservesSharedNamesLegacyRowsAndUnreadableFlag() {
        let sameDisplayName: (String) -> String = { id in
            switch id {
            case "com.example.reader1", "com.example.reader2": "Reader"
            default: id
            }
        }

        // Start with a legacy name-only notice ("Reader") with no bundle IDs.
        let legacyPrior = PendingPermissionResetNotice(hiddenAppNames: ["Reader"], unreadableJournal: false)

        // Deferred retry adds com.example.reader1 ("Reader"): must keep the legacy row AND record the keyed bundle ID.
        let afterFirst = MaintenanceTools.reconciledPendingPermissionResetNotice(
            prior: legacyPrior,
            perAppResult: .deferredWithoutGrant(bundleIDs: ["com.example.reader1"]),
            displayNameForBundleID: sameDisplayName
        )
        #expect(afterFirst?.hiddenBundleIDs == ["com.example.reader1"])
        #expect(afterFirst?.hiddenAppNames == ["Reader"])
        #expect(afterFirst?.legacyHiddenAppNames == ["Reader"])

        // Second deferred retry adds com.example.reader2, which shares the exact display name "Reader".
        // Merge must key by bundle ID so reader2 is NOT deduped away by display name.
        let afterSecond = MaintenanceTools.reconciledPendingPermissionResetNotice(
            prior: afterFirst,
            perAppResult: .deferredWithoutGrant(bundleIDs: ["com.example.reader2"]),
            displayNameForBundleID: sameDisplayName
        )
        #expect(afterSecond?.hiddenBundleIDs == ["com.example.reader1", "com.example.reader2"])
        #expect(afterSecond?.hiddenAppNames == ["Reader", "Reader"])
        #expect(afterSecond?.legacyHiddenAppNames == ["Reader"])

        // Mark unreadable journal on top of the keyed + legacy rows.
        let afterUnreadable = MaintenanceTools.reconciledPendingPermissionResetNotice(
            prior: afterSecond,
            perAppResult: .deferredUnreadableJournal(.corrupt),
            displayNameForBundleID: sameDisplayName
        )
        #expect(afterUnreadable?.unreadableJournal == true)
        #expect(afterUnreadable?.hiddenBundleIDs == ["com.example.reader1", "com.example.reader2"])
        #expect(afterUnreadable?.legacyHiddenAppNames == ["Reader"])

        // Verifying restoration of ONLY com.example.reader1 must remove ONLY com.example.reader1,
        // preserving com.example.reader2 (same display name!), the legacy "Reader" row, and unreadableJournal.
        let afterPruningOne = MaintenanceTools.reconciledPendingPermissionResetNotice(
            prior: afterUnreadable,
            perAppResult: .restored(bundleIDs: ["com.example.reader1"], replayedCount: 1),
            displayNameForBundleID: sameDisplayName
        )
        #expect(afterPruningOne?.hiddenBundleIDs == ["com.example.reader2"])
        #expect(afterPruningOne?.hiddenAppNames == ["Reader"])
        #expect(afterPruningOne?.legacyHiddenAppNames == ["Reader"])
        #expect(afterPruningOne?.unreadableJournal == true)

        // Verifying com.example.reader2 still keeps the legacy name-only row and unreadableJournal.
        let afterPruningTwo = MaintenanceTools.reconciledPendingPermissionResetNotice(
            prior: afterPruningOne,
            perAppResult: .restored(bundleIDs: ["com.example.reader2"], replayedCount: 1),
            displayNameForBundleID: sameDisplayName
        )
        #expect(afterPruningTwo?.hiddenBundleIDs == [])
        #expect(afterPruningTwo?.legacyHiddenAppNames == ["Reader"])
        #expect(afterPruningTwo?.allRemainingHiddenAppNames == ["Reader"])
        #expect(afterPruningTwo?.unreadableJournal == true)
        // Re-deferring and re-restoring an already-verified name must deduplicate `verifiedRestoredAppNames`.
        let redeferred = MaintenanceTools.reconciledPendingPermissionResetNotice(
            prior: afterPruningTwo,
            perAppResult: .deferredWithoutGrant(bundleIDs: ["com.example.reader1"]),
            displayNameForBundleID: sameDisplayName
        )
        let rerestored = MaintenanceTools.reconciledPendingPermissionResetNotice(
            prior: redeferred,
            perAppResult: .restored(bundleIDs: ["com.example.reader1"], replayedCount: 1),
            displayNameForBundleID: sameDisplayName
        )
        #expect(rerestored?.verifiedRestoredAppNames == ["Reader"], "verifiedRestoredAppNames must deduplicate repeated display names")
    }

    @Test("After a partial TCC failure, a retry failing at lane drain, journal restore, or grant revoke keeps reset stand-down active")
    @MainActor
    func resetPermissionsFailedRetryAfterPartialTCCFailureKeepsStandDownAtEveryEarlierStep() async throws {
        let (control, root, _) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }

        enum FailureMode {
            case tcc, drain, restore, revoke, none
        }
        let mode = FixtureState(FailureMode.tcc)

        let env = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: {
                if mode.value == .drain { throw MaintenanceTools.ToolError.repairDrainTimedOut }
                return nil
            },
            releaseRepairLane: { _ in },
            isMoveInFlight: { false },
            isCoexistenceActiveNow: { false },
            restorePerAppHides: { _ in
                mode.value == .restore ? .restoreFailed(detail: "restore failed") : .nothingToRestore
            },
            revokeGrants: {
                if mode.value == .revoke { throw GrantStoreError.lockFailed("busy") }
                try await mechanism.revokePickedFileGrants()
            },
            onGrantsRevoked: {},
            clearLegacyDefaults: {},
            loadPendingNotice: { nil },
            savePendingNotice: { _ in },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { _ in
                if mode.value == .tcc { throw MaintenanceTools.ToolError.commandFailed("tccutil", 1, "denied") }
            },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { $0 },
            sleep: { _ in }
        )

        // Attempt 1: partial TCC failure leaves `.resettingPermissions` active and releases the exclusive gate.
        await #expect(throws: MaintenanceTools.ToolError.self) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: env)
        }
        #expect(mechanism.hasStandDown(.resettingPermissions))
        #expect(session.activeExclusiveOperation == nil)

        // Attempt 2..4: retries failing at lane drain, journal restore, and grant revoke must all preserve stand-down.
        for earlyFailure in [FailureMode.drain, .restore, .revoke] {
            mode.value = earlyFailure
            await #expect(throws: MaintenanceTools.ToolError.self) {
                _ = try await MaintenanceTools.resetAppPermissions(environment: env)
            }
            #expect(
                mechanism.hasStandDown(.resettingPermissions),
                "retry failing at \(earlyFailure) must not clear stand-down left by earlier partial TCC failure"
            )
            #expect(session.activeExclusiveOperation == nil)
        }

        // Attempt 5: retry succeeds cleanly.
        mode.value = .none
        let message = try await MaintenanceTools.resetAppPermissions(environment: env)
        #expect(message == "Permissions cleared. Quitting…")
    }

    @Test("Reset drain never takes over an active repair past staleAfter, and normal waiters cannot take over reset's exclusive hold")
    @MainActor
    func resetPermissionsDrainNeverTakesOverActiveRepairAndCannotBeTakenOverWhileHeld() async throws {
        let repairs = RepairOrchestrator(staleAfter: .milliseconds(40))
        let lane = repairs.lane

        // Direction A: active repair holds the lane past staleAfter -> exclusive drain aborts with timeout, zero takeovers.
        let repairHold = try #require(await repairs.enter(.deferredLayoutReconcile, priority: .automatic))
        await #expect(throws: MaintenanceTools.ToolError.repairDrainTimedOut) {
            _ = try await repairs.drainAndHoldForExclusiveMaintenance(timeout: .milliseconds(120))
        }
        #expect(lane.takeovers == 0, "exclusive drain must never take over an active repair")
        #expect(lane.isHolding(repairHold))

        // When the active repair actually leaves cleanly (even past staleAfter), exclusive drain succeeds without takeover.
        let drainTask = Task { @MainActor in
            try await repairs.drainAndHoldForExclusiveMaintenance(timeout: .seconds(2))
        }
        try await Task.sleep(for: .milliseconds(70))
        #expect(lane.takeovers == 0)
        #expect(lane.isHolding(repairHold))
        repairs.leave(repairHold)
        let resetHold = try await drainTask.value
        #expect(lane.takeovers == 0)
        #expect(lane.isHolding(resetHold))

        // Direction B: while reset holds the exclusive hold, neither the stale timer nor a late stale entrant
        // (past staleAfter) may take it over.
        let waiterAdmitted = Mutex(false)
        let waiterTask = Task { @MainActor in
            if let hold = await repairs.enter(.authoredOrderApply, priority: .user) {
                waiterAdmitted.withLock { $0 = true }
                repairs.leave(hold)
            }
        }
        // Direct stale-entry probe (`enter(..., at: ContinuousClock.now + staleAfter + 1s)`, covering RepairLane.swift:185).
        let lateEntrantAdmitted = Mutex(false)
        let lateEntrantTask = Task { @MainActor in
            if let hold = await lane.enter(.authoredOrderApply, priority: .user, at: ContinuousClock.now + .seconds(1)) {
                lateEntrantAdmitted.withLock { $0 = true }
                lane.leave(hold)
            }
        }
        try await Task.sleep(for: .milliseconds(120))
        #expect(lane.takeovers == 0, "normal waiter and late stale entrant must not take over reset's exclusive hold")
        #expect(lane.isHolding(resetHold))
        #expect(!waiterAdmitted.withLock { $0 })
        #expect(!lateEntrantAdmitted.withLock { $0 })

        repairs.leave(resetHold)
        await waiterTask.value
        await lateEntrantTask.value
        #expect(waiterAdmitted.withLock { $0 })
        #expect(lateEntrantAdmitted.withLock { $0 })
        #expect(lane.takeovers == 0)

        // Direction C: while reset waits on an active repair, neither an already-queued ordinary waiter nor
        // a late ordinary entrant past staleAfter may take over the repair; once reset times out, the ordinary
        // waiter's stale timer re-arms so it is NOT stranded. Driven with a deterministic manual clock so no
        // wall-clock stall can race the 40 ms stale limit or the 600 ms timeout.
        let clockC = ManualRepairClock()
        let laneC = RepairLane(staleAfter: .milliseconds(40), timerClock: clockC.repairClock)
        let staleRepair = try #require(await laneC.enter(.deferredLayoutReconcile, priority: .automatic))
        var staleRepairLeft = false
        let leaveStaleRepairOnce: @MainActor () -> Void = {
            if !staleRepairLeft {
                staleRepairLeft = true
                laneC.leave(staleRepair)
            }
        }
        defer { leaveStaleRepairOnce() }

        let preQueuedAdmitted = Mutex(false)
        let preQueuedDone = Mutex(false)
        let preQueuedTask = Task { @MainActor in
            defer { preQueuedDone.withLock { $0 = true } }
            if let hold = await laneC.enter(.authoredOrderApply, priority: .user) {
                preQueuedAdmitted.withLock { $0 = true }
                laneC.leave(hold)
            }
        }
        guard await Self.waitUntil(timeout: .milliseconds(500), condition: { laneC.queued.contains(.authoredOrderApply) }) else {
            preQueuedTask.cancel()
            leaveStaleRepairOnce()
            _ = await preQueuedTask.value
            Issue.record("expected preQueuedTask to queue behind staleRepair")
            return
        }

        // Virtual time stays at T = 0 until explicitly advanced, so 40 ms staleAfter and 600 ms timeout never race.
        let blockedDrainTask = Task { @MainActor in
            await laneC.enterExclusive(.permissionReset, timeout: .milliseconds(600))
        }
        guard await Self.waitUntil(
            timeout: .milliseconds(500),
            condition: { laneC.queued.contains(.permissionReset) && clockC.hasPendingTimeout }
        ) else {
            blockedDrainTask.cancel()
            preQueuedTask.cancel()
            leaveStaleRepairOnce()
            _ = await blockedDrainTask.value
            _ = await preQueuedTask.value
            Issue.record("expected blockedDrainTask to queue behind staleRepair")
            return
        }

        // Late ordinary entrant arrives past staleAfter while reset is confirmed queued: must queue, NOT take over staleRepair.
        let lateWhileResetWaitsAdmitted = Mutex(false)
        let lateWhileResetWaitsDone = Mutex(false)
        let lateWhileResetWaits = Task { @MainActor in
            defer { lateWhileResetWaitsDone.withLock { $0 = true } }
            if let hold = await laneC.enter(.manualLayoutEdit, priority: .user, at: clockC.current + .seconds(1)) {
                lateWhileResetWaitsAdmitted.withLock { $0 = true }
                laneC.leave(hold)
            }
        }
        guard await Self.waitUntil(timeout: .milliseconds(500), condition: { laneC.queued.contains(.manualLayoutEdit) }) else {
            lateWhileResetWaits.cancel()
            blockedDrainTask.cancel()
            preQueuedTask.cancel()
            leaveStaleRepairOnce()
            _ = await lateWhileResetWaits.value
            _ = await blockedDrainTask.value
            _ = await preQueuedTask.value
            Issue.record("expected lateWhileResetWaits to queue instead of taking over staleRepair")
            return
        }

        // Advance virtual time to 80 ms: past staleAfter (40 ms) and well before the 600 ms exclusive timeout.
        clockC.advance(by: .milliseconds(80))
        await mainActorQueueDrained()
        #expect(laneC.queued.contains(.permissionReset), "snapshot must occur while exclusive drain is still queued")
        #expect(laneC.takeovers == 0, "no ordinary entrant or waiter may take over while exclusive drain waits")
        #expect(laneC.isHolding(staleRepair))
        #expect(!preQueuedAdmitted.withLock { $0 })
        #expect(!lateWhileResetWaitsAdmitted.withLock { $0 })

        // Now advance virtual time past the 600 ms timeout; exclusive drain times out and re-arms the stale timer.
        clockC.advance(by: .milliseconds(600))
        let drainOutcome = await blockedDrainTask.value
        #expect(drainOutcome == .timedOut)

        // After exclusive drain timed out, ordinary stale handling must re-arm within a bounded deadline.
        let recoveredAfterTimeout = await Self.waitUntil(timeout: .milliseconds(500)) {
            preQueuedDone.withLock { $0 } && lateWhileResetWaitsDone.withLock { $0 }
        }
        #expect(recoveredAfterTimeout, "ordinary waiters must not be stranded after reset timeout")
        if !recoveredAfterTimeout {
            preQueuedTask.cancel()
            lateWhileResetWaits.cancel()
            leaveStaleRepairOnce()
            _ = await preQueuedTask.value
            _ = await lateWhileResetWaits.value
            return
        }
        _ = await preQueuedTask.value
        _ = await lateWhileResetWaits.value
        #expect(preQueuedAdmitted.withLock { $0 })
        #expect(lateWhileResetWaitsAdmitted.withLock { $0 })
        #expect(laneC.takeovers >= 1)

        // Direction D: staleRepair was taken over and has NOT yet called leave() (`takenOverTokens` non-empty).
        // Immediate entry (`enterExclusive`) must refuse admission while `holder == nil`, and fairness guards
        // keep ordinary callers (`enterIfFree`, `enter`) from slipping ahead of the waiting exclusive drain.
        #expect(laneC.current == nil)
        let blockedByTakenOverDone = Mutex(false)
        let blockedByTakenOverTask = Task { @MainActor in
            defer { blockedByTakenOverDone.withLock { $0 = true } }
            return await laneC.enterExclusive(.permissionReset, timeout: .milliseconds(80))
        }
        guard await Self.waitUntil(
            timeout: .milliseconds(500),
            condition: { clockC.hasPendingTimeout || blockedByTakenOverDone.withLock { $0 } }
        ) else {
            blockedByTakenOverTask.cancel()
            leaveStaleRepairOnce()
            if case let .admitted(hold) = await blockedByTakenOverTask.value { laneC.leave(hold) }
            Issue.record("expected blockedByTakenOverTask to register its manual timeout or finish")
            return
        }
        if !blockedByTakenOverDone.withLock({ $0 }) {
            clockC.advance(by: .milliseconds(100))
        }
        guard await Self.waitUntil(
            timeout: .milliseconds(500),
            condition: { blockedByTakenOverDone.withLock { $0 } }
        ) else {
            blockedByTakenOverTask.cancel()
            leaveStaleRepairOnce()
            if case let .admitted(hold) = await blockedByTakenOverTask.value { laneC.leave(hold) }
            Issue.record("expected blockedByTakenOverTask to finish after advancing the manual clock")
            return
        }
        let blockedByTakenOver = await blockedByTakenOverTask.value
        #expect(blockedByTakenOver == .timedOut, "immediate exclusive entry must wait while a taken-over repair has not left")
        if case let .admitted(unexpectedHold) = blockedByTakenOver {
            laneC.leave(unexpectedHold)
            return
        }

        let waitingForTakenOverLeaveDone = Mutex(false)
        let waitingForTakenOverLeave = Task { @MainActor in
            defer { waitingForTakenOverLeaveDone.withLock { $0 = true } }
            return await laneC.enterExclusive(.permissionReset, timeout: .seconds(2))
        }
        guard await Self.waitUntil(timeout: .milliseconds(500), condition: { laneC.queued.contains(.permissionReset) }) else {
            waitingForTakenOverLeave.cancel()
            leaveStaleRepairOnce()
            if case let .admitted(hold) = await waitingForTakenOverLeave.value { laneC.leave(hold) }
            Issue.record("expected waitingForTakenOverLeave to queue while taken-over repair has not left")
            return
        }
        #expect(laneC.enterIfFree(.manualLayoutEdit) == nil, "enterIfFree must not slip ahead of a waiting exclusive drain")

        let ordinaryBehindResetAdmitted = Mutex(false)
        let ordinaryBehindResetDone = Mutex(false)
        let ordinaryBehindReset = Task { @MainActor in
            defer { ordinaryBehindResetDone.withLock { $0 = true } }
            if let hold = await laneC.enter(.authoredOrderApply, priority: .user) {
                ordinaryBehindResetAdmitted.withLock { $0 = true }
                laneC.leave(hold)
            }
        }
        guard await Self.waitUntil(timeout: .milliseconds(500), condition: { laneC.queued.contains(.authoredOrderApply) }) else {
            ordinaryBehindReset.cancel()
            waitingForTakenOverLeave.cancel()
            leaveStaleRepairOnce()
            _ = await ordinaryBehindReset.value
            if case let .admitted(hold) = await waitingForTakenOverLeave.value { laneC.leave(hold) }
            Issue.record("expected ordinaryBehindReset to queue behind waiting exclusive drain")
            return
        }
        #expect(!ordinaryBehindResetAdmitted.withLock { $0 })

        leaveStaleRepairOnce()
        guard await Self.waitUntil(
            timeout: .milliseconds(500),
            condition: { waitingForTakenOverLeaveDone.withLock { $0 } }
        ) else {
            waitingForTakenOverLeave.cancel()
            ordinaryBehindReset.cancel()
            if case let .admitted(hold) = await waitingForTakenOverLeave.value { laneC.leave(hold) }
            _ = await ordinaryBehindReset.value
            Issue.record("expected exclusive drain to promote once taken-over repair left")
            return
        }
        guard case let .admitted(finalResetHold) = await waitingForTakenOverLeave.value else {
            ordinaryBehindReset.cancel()
            _ = await ordinaryBehindReset.value
            Issue.record("exclusive drain should admit once taken-over repair leaves")
            return
        }
        #expect(!ordinaryBehindResetAdmitted.withLock { $0 })
        laneC.leave(finalResetHold)
        let ordinaryFinished = await Self.waitUntil(timeout: .milliseconds(500)) { ordinaryBehindResetDone.withLock { $0 } }
        #expect(ordinaryFinished)
        if !ordinaryFinished { ordinaryBehindReset.cancel() }
        _ = await ordinaryBehindReset.value

        // Direction E (queued-promotion guard): H1 is taken over by H2; exclusive drain queues behind H2;
        // H2 leaves FIRST while H1 is still outstanding. `admitNextWaiter` must NOT promote the reset until H1 leaves.
        let laneE = RepairLane(staleAfter: .milliseconds(40))
        let h1 = try #require(await laneE.enter(.deferredLayoutReconcile, priority: .automatic))
        var h1Left = false
        let leaveH1Once: @MainActor () -> Void = {
            if !h1Left { h1Left = true; laneE.leave(h1) }
        }
        defer { leaveH1Once() }

        let h2 = try #require(await laneE.enter(.authoredOrderApply, priority: .user, at: ContinuousClock.now + .seconds(1)))
        var h2Left = false
        let leaveH2Once: @MainActor () -> Void = {
            if !h2Left { h2Left = true; laneE.leave(h2) }
        }
        defer { leaveH2Once() }
        #expect(laneE.takeovers == 1)
        #expect(laneE.isHolding(h2))

        let queuedResetAdmitted = Mutex(false)
        let queuedResetTask = Task { @MainActor in
            let outcome = await laneE.enterExclusive(.permissionReset, timeout: .seconds(2))
            if case .admitted = outcome { queuedResetAdmitted.withLock { $0 = true } }
            return outcome
        }
        #expect(await Self.waitUntil(timeout: .milliseconds(500)) { laneE.queued.contains(.permissionReset) })

        // Release H2 while displaced H1 is still live: reset must stay queued.
        leaveH2Once()
        try await Task.sleep(for: .milliseconds(80))
        #expect(laneE.current == nil)
        #expect(!queuedResetAdmitted.withLock { $0 }, "queued exclusive drain must wait for displaced H1 after H2 leaves")
        #expect(laneE.queued.contains(.permissionReset))

        // Release displaced H1: queued reset now promotes cleanly.
        leaveH1Once()
        let promotedAfterH1Left = await Self.waitUntil(timeout: .milliseconds(500)) { queuedResetAdmitted.withLock { $0 } }
        #expect(promotedAfterH1Left)
        if !promotedAfterH1Left { queuedResetTask.cancel() }
        if case let .admitted(promotedHold) = await queuedResetTask.value {
            laneE.leave(promotedHold)
        }

        // Direction F (cancellation recovery): cancelling a queued exclusive drain re-arms the stale timer
        // so an ordinary waiter behind a stale holder is not stranded (driven by manual clock).
        let clockF = ManualRepairClock()
        let laneF = RepairLane(staleAfter: .milliseconds(40), timerClock: clockF.repairClock)
        let staleF = try #require(await laneF.enter(.deferredLayoutReconcile, priority: .automatic))
        var staleFLeft = false
        let leaveStaleFOnce: @MainActor () -> Void = {
            if !staleFLeft { staleFLeft = true; laneF.leave(staleF) }
        }
        defer { leaveStaleFOnce() }

        let cancelWaiterAdmitted = Mutex(false)
        let cancelWaiterDone = Mutex(false)
        let cancelWaiterTask = Task { @MainActor in
            defer { cancelWaiterDone.withLock { $0 = true } }
            if let hold = await laneF.enter(.authoredOrderApply, priority: .user) {
                cancelWaiterAdmitted.withLock { $0 = true }
                laneF.leave(hold)
            }
        }
        guard await Self.waitUntil(timeout: .milliseconds(500), condition: { laneF.queued.contains(.authoredOrderApply) }) else {
            cancelWaiterTask.cancel()
            leaveStaleFOnce()
            _ = await cancelWaiterTask.value
            Issue.record("expected cancelWaiterTask to queue behind staleF")
            return
        }

        let cancelledResetTask = Task { @MainActor in
            await laneF.enterExclusive(.permissionReset, timeout: .seconds(5))
        }
        guard await Self.waitUntil(timeout: .milliseconds(500), condition: { laneF.queued.contains(.permissionReset) }) else {
            cancelledResetTask.cancel()
            cancelWaiterTask.cancel()
            leaveStaleFOnce()
            _ = await cancelledResetTask.value
            _ = await cancelWaiterTask.value
            Issue.record("expected cancelledResetTask to queue behind staleF")
            return
        }

        // Advance past staleAfter while reset is queued, then cancel reset so stale timer re-arms immediately.
        clockF.advance(by: .milliseconds(80))
        cancelledResetTask.cancel()
        #expect(await cancelledResetTask.value == .cancelled)

        let recoveredAfterCancel = await Self.waitUntil(timeout: .milliseconds(500)) { cancelWaiterDone.withLock { $0 } }
        #expect(recoveredAfterCancel, "cancelling exclusive drain must re-arm stale timer for waiting ordinary work")
        if !recoveredAfterCancel {
            cancelWaiterTask.cancel()
            leaveStaleFOnce()
        }
        _ = await cancelWaiterTask.value
        #expect(cancelWaiterAdmitted.withLock { $0 })
        #expect(laneF.takeovers >= 1)
    }

    @Test("Coexistence is re-read inside journal.lock at the write boundary and corrupt journals are never quarantined during conflict")
    @MainActor
    func resetPermissionsRechecksCoexistenceUnderJournalLockAndNeverQuarantinesDuringConflict() async throws {
        // 1. Conflict starts while reset waits on journal.lock -> write is aborted cleanly.
        do {
            let tracked = try TrackedApplications(pairs: [
                TrackedApplications.Pair(
                    key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.hidden")])]),
                    value: .dictionary(["isAllowed": .bool(false)])
                ),
            ]).plist()
            let prefs = InMemoryPreferences()
            let (control, root, home) = try Self.makeControl(preferences: prefs)
            defer { try? FileManager.default.removeItem(at: root) }
            try prefs.write(tracked, forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: home))
            let writesBefore = prefs.writeCount
            try control.journal.update { journal in
                journal.recordTrackedWrite(bundleID: "com.example.hidden", previous: true, written: false, temporary: false)
            }

            let conflictFlag = Mutex(false)
            let (lockHeldStream, lockHeldContinuation) = AsyncStream<Void>.makeStream()
            let (lockDoneStream, lockDoneContinuation) = AsyncStream<Void>.makeStream()
            let releaseLock = DispatchSemaphore(value: 0)
            let journalLock = control.journal.lock
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    lockHeldContinuation.finish()
                    lockDoneContinuation.yield()
                    lockDoneContinuation.finish()
                }
                try? journalLock.withLock {
                    lockHeldContinuation.yield()
                    lockHeldContinuation.finish()
                    _ = releaseLock.wait(timeout: .now() + 5)
                }
            }
            for await _ in lockHeldStream { break }

            let mechanism = MenuBarMechanism(testing: control)
            let restoreTask = Task { @MainActor in
                try await mechanism.restorePerAppHidesForPermissionReset(
                    isCoexistenceActive: { conflictFlag.withLock { $0 } },
                    hasTrackedGrantOverride: true
                )
            }

            // Wait briefly so reset queues on journal.lock, then start another manager before releasing lock.
            try await Task.sleep(for: .milliseconds(80))
            conflictFlag.withLock { $0 = true }
            releaseLock.signal()
            for await _ in lockDoneStream { break }

            let result = try await restoreTask.value
            #expect(result == .blockedByCoexistence(bundleIDs: ["com.example.hidden"]))
            #expect(prefs.writeCount == writesBefore, "no Control Center write may occur when coexistence started during lock wait")
        }

        // 2a. Conflict starts during grant-reactivation retry (after PreferenceError.accessDenied) -> entry
        // `checkCoexistence()` aborts BEFORE re-entering `allowance.restore` (no 2nd preference read, no backup, no write).
        do {
            let tracked = try TrackedApplications(pairs: [
                TrackedApplications.Pair(
                    key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.retry")])]),
                    value: .dictionary(["isAllowed": .bool(false)])
                ),
            ]).plist()
            let conflictFlag = Mutex(false)
            let backing = InMemoryPreferences()
            let flakyPrefs = FailOnceAccessDeniedPreferences(backing: backing) {
                conflictFlag.withLock { $0 = true }
            }
            let (control, root, home) = try Self.makeControl(preferences: flakyPrefs, requiresGrants: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let files = try Self.seedGrantFiles(in: home)
            try control.grants.store(pickedURL: files.tracked, for: .tracked)
            try backing.write(tracked, forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: home))
            let writesBefore = backing.writeCount
            try control.journal.update { journal in
                journal.recordTrackedWrite(bundleID: "com.example.retry", previous: true, written: false, temporary: false)
            }

            let mechanism = MenuBarMechanism(testing: control)
            let result = try await mechanism.restorePerAppHidesForPermissionReset(
                isCoexistenceActive: { conflictFlag.withLock { $0 } },
                hasTrackedGrantOverride: true
            )
            #expect(result == .blockedByCoexistence(bundleIDs: ["com.example.retry"]))
            #expect(flakyPrefs.readCount == 1, "entry coexistence check on retry must abort before a second preference read")
            #expect(backing.writeCount == writesBefore, "retry after grant reactivation must not write when coexistence started")
            let stillHidden = try TrackedApplications(plist: backing.externalRead(TrackedApplications.preferenceKey, in: .controlCenter(home: home)))
            #expect(stillHidden.isAllowed(bundleID: "com.example.retry") == false)
        }

        // 2b. Conflict starts AFTER attempt entry and `allowance.read()`, right BEFORE `preferences.write(...)` ->
        // `beforeWrite` before preferences write aborts with zero preference writes and zero journal removals.
        do {
            let tracked = try TrackedApplications(pairs: [
                TrackedApplications.Pair(
                    key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.beforewrite")])]),
                    value: .dictionary(["isAllowed": .bool(false)])
                ),
            ]).plist()
            let conflictFlag = Mutex(false)
            let backing = InMemoryPreferences()
            let hookedPrefs = ReadHookPreferences(backing: backing) { readNumber in
                if readNumber == 1 {
                    conflictFlag.withLock { $0 = true }
                }
            }
            let (control, root, home) = try Self.makeControl(preferences: hookedPrefs)
            defer { try? FileManager.default.removeItem(at: root) }
            try backing.write(tracked, forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: home))
            let writesBefore = backing.writeCount
            try control.journal.update { journal in
                journal.recordTrackedWrite(bundleID: "com.example.beforewrite", previous: true, written: false, temporary: false)
            }

            let mechanism = MenuBarMechanism(testing: control)
            let result = try await mechanism.restorePerAppHidesForPermissionReset(
                isCoexistenceActive: { conflictFlag.withLock { $0 } },
                hasTrackedGrantOverride: true
            )
            #expect(result == .blockedByCoexistence(bundleIDs: ["com.example.beforewrite"]))
            #expect(backing.writeCount == writesBefore, "beforeWrite guard must prevent preference write when conflict starts mid-attempt")
            #expect(try control.journal.load().tracked["com.example.beforewrite"] != nil)
        }

        // 2c. Conflict starts AFTER `preferences.write(...)` and during post-write read-back, right BEFORE
        // `journal.update(...)` -> second `beforeWrite` guard aborts before mutating the journal.
        do {
            let tracked = try TrackedApplications(pairs: [
                TrackedApplications.Pair(
                    key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.beforejournal")])]),
                    value: .dictionary(["isAllowed": .bool(false)])
                ),
            ]).plist()
            let conflictFlag = Mutex(false)
            let backing = InMemoryPreferences()
            let hookedPrefs = ReadHookPreferences(backing: backing) { readNumber in
                // Read #1 is initial restore read; Read #2 is post-write read-back right before journal.update.
                if readNumber == 2 {
                    conflictFlag.withLock { $0 = true }
                }
            }
            let (control, root, home) = try Self.makeControl(preferences: hookedPrefs)
            defer { try? FileManager.default.removeItem(at: root) }
            try backing.write(tracked, forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: home))
            try control.journal.update { journal in
                journal.recordTrackedWrite(bundleID: "com.example.beforejournal", previous: true, written: false, temporary: false)
            }

            let mechanism = MenuBarMechanism(testing: control)
            let result = try await mechanism.restorePerAppHidesForPermissionReset(
                isCoexistenceActive: { conflictFlag.withLock { $0 } },
                hasTrackedGrantOverride: true
            )
            #expect(result == .blockedByCoexistence(bundleIDs: ["com.example.beforejournal"]))
            #expect(
                try control.journal.load().tracked["com.example.beforejournal"] != nil,
                "second beforeWrite guard must abort before mutating journal.json when conflict starts between read-back and journal update"
            )
        }

        // 2d. An entry already back at its original value needs no preference write; a conflict that starts at the
        // restore's read must still stop its journal removal (the `beforeWrite` before `journal.update`).
        do {
            let tracked = try TrackedApplications(pairs: [
                TrackedApplications.Pair(
                    key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.alreadyon")])]),
                    value: .dictionary(["isAllowed": .bool(true)])
                ),
            ]).plist()
            let conflictFlag = Mutex(false)
            let backing = InMemoryPreferences()
            let hookedPrefs = ReadHookPreferences(backing: backing) { readNumber in
                // Read #1 is the restore's own read, after the entry checks and before the journal removal.
                if readNumber == 1 {
                    conflictFlag.withLock { $0 = true }
                }
            }
            let (control, root, home) = try Self.makeControl(preferences: hookedPrefs)
            defer { try? FileManager.default.removeItem(at: root) }
            try backing.write(tracked, forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: home))
            let writesBefore = backing.writeCount
            try control.journal.update { journal in
                journal.recordTrackedWrite(bundleID: "com.example.alreadyon", previous: true, written: false, temporary: false)
            }

            let mechanism = MenuBarMechanism(testing: control)
            let result = try await mechanism.restorePerAppHidesForPermissionReset(
                isCoexistenceActive: { conflictFlag.withLock { $0 } },
                hasTrackedGrantOverride: true
            )
            #expect(result == .blockedByCoexistence(bundleIDs: ["com.example.alreadyon"]))
            #expect(backing.writeCount == writesBefore, "an entry already at its original value writes no preference")
            #expect(
                try control.journal.load().tracked["com.example.alreadyon"] != nil,
                "the beforeWrite guard before journal.update must keep the entry when conflict starts during the restore"
            )
        }

        // 3. Corrupt journal while coexistence is active must not be renamed/quarantined on disk and reports `.corrupt`.
        do {
            let (control, root, _) = try Self.makeControl()
            defer { try? FileManager.default.removeItem(at: root) }
            try Data("corrupt-json".utf8).write(to: control.journal.url)
            let mechanism = MenuBarMechanism(testing: control)

            let blocked = try await mechanism.restorePerAppHidesForPermissionReset(
                isCoexistenceActive: { true },
                hasTrackedGrantOverride: true
            )
            guard case .blockedByUnreadableJournal(.corrupt, _) = blocked else {
                Issue.record("expected blockedByUnreadableJournal(.corrupt), got \(blocked)")
                return
            }
            #expect(FileManager.default.fileExists(atPath: control.journal.url.path))
            #expect(control.journal.pendingQuarantines().isEmpty, "read-only inspection must not move journal aside during coexistence")
        }
    }

    @Test("A grant picker returning after Reset Permissions began stores nothing and activates nothing")
    @MainActor
    func requestGrantPickerReturningAfterResetBeganStoresNothingAndActivatesNothing() throws {
        // Case A: generation bumped while modal picker is open (even if reset rolled back and stand-down is clear).
        do {
            let (control, root, home) = try Self.makeControl(requiresGrants: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let files = try Self.seedGrantFiles(in: home)
            let mechanism = MenuBarMechanism(testing: control)
            var stateChanged = false
            mechanism.onStateChange = { stateChanged = true }

            var pickerRan = false
            let granted = mechanism.requestGrant(
                .table,
                exclusiveOperation: { nil },
                runPicker: { target, store, shouldStore in
                    pickerRan = true
                    mechanism.notePermissionResetBegan()
                    return try GrantPanel.storePicked(url: files.table, for: target, store: store, shouldStore: shouldStore)
                }
            )

            #expect(pickerRan)
            #expect(!granted, "generation bump while picker is open must store and activate nothing")
            #expect(!stateChanged)
            #expect(!FileManager.default.fileExists(atPath: control.grants.fileURL.path))
            #expect(!control.grants.hasBookmark(.table))
            #expect(control.grants.activate(.table) != .bookmark(refreshed: false))
        }

        // Case B: live reset stand-down set while picker is open WITHOUT bumping generation -> live canRequestGrant recheck blocks store.
        do {
            let (control, root, home) = try Self.makeControl(requiresGrants: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let files = try Self.seedGrantFiles(in: home)
            let mechanism = MenuBarMechanism(testing: control)

            var pickerRan = false
            let granted = mechanism.requestGrant(
                .table,
                exclusiveOperation: { nil },
                runPicker: { target, store, shouldStore in
                    pickerRan = true
                    mechanism.standDown(cause: .resettingPermissions, reason: "Resetting")
                    return try GrantPanel.storePicked(url: files.table, for: target, store: store, shouldStore: shouldStore)
                }
            )

            #expect(pickerRan)
            #expect(!granted, "live reset stand-down while picker is open must store nothing even without generation bump")
            #expect(!FileManager.default.fileExists(atPath: control.grants.fileURL.path))
            #expect(!control.grants.hasBookmark(.table))
        }
    }
}

/// PreferenceStore wrapper that simulates a lapsed security-scoped bookmark on the first read,
/// invoking `onFirstAccessDenied` right before `withAccess` reactivates the grant and retries.
private nonisolated final class FailOnceAccessDeniedPreferences: PreferenceStore, @unchecked Sendable {
    private let backing: InMemoryPreferences
    private let reads = Mutex(0)
    private let onFirstAccessDenied: @Sendable () -> Void

    var readCount: Int { reads.withLock { $0 } }

    init(backing: InMemoryPreferences, onFirstAccessDenied: @escaping @Sendable () -> Void) {
        self.backing = backing
        self.onFirstAccessDenied = onFirstAccessDenied
    }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        let count = reads.withLock { value -> Int in
            value += 1
            return value
        }
        if count == 1 {
            onFirstAccessDenied()
            throw PreferenceError.accessDenied(path: container.plistPath)
        }
        return try backing.read(key, in: container)
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        try backing.write(value, forKey: key, in: container)
    }
}

/// PreferenceStore wrapper that invokes a callback after each read (1-indexed) to simulate coexistence
/// starting between read and write or between post-write read-back and journal update.
private nonisolated final class ReadHookPreferences: PreferenceStore, @unchecked Sendable {
    private let backing: InMemoryPreferences
    private let reads = Mutex(0)
    private let onAfterRead: @Sendable (Int) -> Void

    init(backing: InMemoryPreferences, onAfterRead: @escaping @Sendable (Int) -> Void) {
        self.backing = backing
        self.onAfterRead = onAfterRead
    }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        let result = try backing.read(key, in: container)
        let count = reads.withLock { value -> Int in
            value += 1
            return value
        }
        onAfterRead(count)
        return result
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        try backing.write(value, forKey: key, in: container)
    }
}

/// Deterministic manual clock for `RepairLane` stale-expiry and exclusive-timeout tests.
@MainActor
private final class ManualRepairClock {
    private struct Waiter {
        let id: UUID
        let deadline: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, Never>
    }

    var current: ContinuousClock.Instant
    private var deadlineWaiters: [Waiter] = []
    private var durationWaiters: [Waiter] = []

    init(start: ContinuousClock.Instant = .now) {
        current = start
    }

    var repairClock: RepairLane.TimerClock {
        RepairLane.TimerClock(
            now: { [weak self] in self?.current ?? .now },
            sleepUntil: { [weak self] deadline in
                guard let self else { return }
                await wait(until: deadline, isDuration: false)
            },
            sleepFor: { [weak self] duration in
                guard let self else { return }
                await wait(until: current + duration, isDuration: true)
            }
        )
    }

    var hasPendingTimeout: Bool {
        !durationWaiters.isEmpty
    }

    func advance(by duration: Duration) {
        current += duration
        let now = current
        var ready = [CheckedContinuation<Void, Never>]()
        deadlineWaiters.removeAll { waiter in
            if waiter.deadline <= now {
                ready.append(waiter.continuation)
                return true
            }
            return false
        }
        durationWaiters.removeAll { waiter in
            if waiter.deadline <= now {
                ready.append(waiter.continuation)
                return true
            }
            return false
        }
        for continuation in ready {
            continuation.resume()
        }
    }

    private func wait(until deadline: ContinuousClock.Instant, isDuration: Bool) async {
        guard current < deadline, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || current >= deadline {
                    continuation.resume()
                    return
                }
                let waiter = Waiter(id: id, deadline: deadline, continuation: continuation)
                if isDuration {
                    durationWaiters.append(waiter)
                } else {
                    deadlineWaiters.append(waiter)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(id: id, isDuration: isDuration)
            }
        }
    }

    private func cancelWaiter(id: UUID, isDuration: Bool) {
        if isDuration {
            if let idx = durationWaiters.firstIndex(where: { $0.id == id }) {
                durationWaiters.remove(at: idx).continuation.resume()
            }
        } else if let idx = deadlineWaiters.firstIndex(where: { $0.id == id }) {
            deadlineWaiters.remove(at: idx).continuation.resume()
        }
    }
}
