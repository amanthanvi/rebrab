//
//  MaintenanceToolsCommandsTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// What the maintenance tools run and report, including the ordered Reset Permissions workflow (03#1).
@Suite("Maintenance tool commands", .serialized, .scratchDefaults)
struct MaintenanceToolsCommandsTests {
    private static func makeControl(
        preferences: InMemoryPreferences = InMemoryPreferences(),
        requiresGrants: Bool = false
    ) throws -> (control: MenuBarController, root: URL, home: String) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reset-perms-test-\(UUID().uuidString)", isDirectory: true)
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

    @Test("Resetting permissions resets only Accessibility and Screen Recording, only for the given app")
    func permissionResetArguments() {
        #expect(MaintenanceTools.permissionResetArguments(bundleID: "com.example.app") == [
            ["reset", "Accessibility", "com.example.app"],
            ["reset", "ScreenCapture", "com.example.app"],
        ])
    }

    @Test("Resetting permissions forgets every picked file, and nothing else")
    @MainActor
    func pickedFileGrantsAreForgotten() throws {
        let suiteName = ScratchDefaults.name("MaintenanceToolsCommandsTests")
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { ScratchDefaults.remove(suiteName) }
        for key in MaintenanceTools.pickedFileBookmarkKeys {
            defaults.set(Data([1]), forKey: key)
        }
        defaults.set(true, forKey: "RememberSearchQuery")

        MaintenanceTools.removePickedFileGrants(from: defaults)
        for key in MaintenanceTools.pickedFileBookmarkKeys {
            #expect(defaults.object(forKey: key) == nil, "\(key) stays granted")
        }
        #expect(defaults.bool(forKey: "RememberSearchQuery"))
    }

    @Test("Every picked file Rebrab asks for has its grant cleared")
    func pickedFileKeysCoverEveryPicker() {
        #expect(Set(MaintenanceTools.pickedFileBookmarkKeys) == [
            "MenuBarLayoutTableBookmark", "NativeAppHidingAppListBookmark", "NativeVisibilityRecoveryFileBookmark", "ProfileSyncV1",
        ])
    }

    @Test("A failed command names itself and its exit status, with its output when there is any")
    func failureText() {
        let quiet = MaintenanceTools.ToolError.commandFailed("tccutil", 1, "  \n")
        let noisy = MaintenanceTools.ToolError.commandFailed("killall", 2, "\nNo matching processes\n")
        #expect(quiet.errorDescription == "tccutil failed with exit status 1.")
        #expect(noisy.errorDescription == "killall failed with exit status 2: No matching processes")
    }

    @Test("Reset Permissions runs in exact order: stand down -> drain -> restore -> revoke -> clear legacy -> tccutil")
    @MainActor
    func resetPermissionsRunsInOrderStandDownDrainRestoreRevokeClearLegacyThenTCC() async throws {
        let (control, root, home) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try Self.seedGrantFiles(in: home)
        try control.grants.store(pickedURL: files.table, for: .table)
        try control.grants.store(pickedURL: files.tracked, for: .tracked)

        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }
        let repairs = RepairOrchestrator()
        var steps = [String]()
        var moveChecks = 0

        let suiteName = ScratchDefaults.name("ResetOrder")
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { ScratchDefaults.remove(suiteName) }
        for key in MaintenanceTools.pickedFileBookmarkKeys {
            defaults.set(Data([1]), forKey: key)
        }

        let environment = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: {
                #expect(mechanism.hasStandDown(.resettingPermissions), "stand-down must happen before draining")
                #expect(session.activeExclusiveOperation == .resettingPermissions)
                steps.append("drain")
                return try await repairs.drainAndHoldForExclusiveMaintenance()
            },
            releaseRepairLane: { repairs.leave($0) },
            isMoveInFlight: {
                moveChecks += 1
                return moveChecks == 1
            },
            isCoexistenceActiveNow: { false },
            restorePerAppHides: { isCoexistenceActive in
                #expect(!isCoexistenceActive())
                steps.append("restorePerApp")
                return .nothingToRestore
            },
            revokeGrants: {
                steps.append("revokeGrants")
                try await mechanism.revokePickedFileGrants()
            },
            onGrantsRevoked: { steps.append("notifyRevoked") },
            clearLegacyDefaults: {
                steps.append("clearLegacy")
                MaintenanceTools.removePickedFileGrants(from: defaults)
            },
            loadPendingNotice: { MaintenanceTools.loadPendingPermissionResetNotice(from: defaults) },
            savePendingNotice: { MaintenanceTools.savePendingPermissionResetNotice($0, to: defaults) },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { args in
                steps.append("tcc:\(args.joined(separator: ":"))")
            },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { $0 },
            sleep: { _ in steps.append("waitMove") }
        )

        let message = try await MaintenanceTools.resetAppPermissions(environment: environment)
        #expect(message == "Permissions cleared. Quitting…")
        #expect(steps == [
            "drain",
            "waitMove",
            "restorePerApp",
            "revokeGrants",
            "notifyRevoked",
            "clearLegacy",
            "tcc:reset:Accessibility:com.amanthanvi.rebrab.dev",
            "tcc:reset:ScreenCapture:com.amanthanvi.rebrab.dev",
        ])
        #expect(!FileManager.default.fileExists(atPath: control.grants.fileURL.path))
        #expect(mechanism.hasStandDown(.resettingPermissions))
        #expect(session.activeExclusiveOperation == .resettingPermissions)
        for key in MaintenanceTools.pickedFileBookmarkKeys {
            #expect(defaults.object(forKey: key) == nil)
        }
    }

    @Test("A failed recovery handoff retries a closed placement unless another manager has taken control")
    @MainActor
    func failedRecoveryHandoffResumesWhenIdle() async throws {
        let (control, root, _) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        var retries = 0
        session.restorePendingPlacement = { [unowned session] _ in
            #expect(session.activeExclusiveOperation == nil)
            retries += 1
        }
        for otherManager in [false, true] {
            await #expect(throws: CancellationError.self) {
                try await NativeVisibilityRecoveryLaunch.openRecovery(session: session) {
                    #expect(session.activeExclusiveOperation == .openingRecovery)
                    if otherManager { mechanism.standDown(because: "manager") }
                    throw CancellationError()
                }
            }
            #expect(session.activeExclusiveOperation == nil)
            #expect(retries == 1)
            #expect(mechanism.standDownReason == (otherManager ? "manager" : nil))
        }
    }

    @Test("Reset Permissions drains RepairLane, aborts cleanly on cancellation, and rejects overlapping maintenance")
    @MainActor
    func resetPermissionsRefusesOnQueuedMoveCancellationAndOverlappingMaintenance() async throws {
        let (control, root, _) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }
        let repairs = RepairOrchestrator()

        var placementRetries = 0
        session.restorePendingPlacement = { [unowned session] _ in
            #expect(!Task.isCancelled)
            #expect(session.activeExclusiveOperation == nil)
            placementRetries += 1
        }

        // Occupy RepairLane with an active move and queue an automatic pass behind it.
        let activeMove = try #require(try await repairs.beginMove())
        var autoAdmitted = false
        let queuedAuto = Task { @MainActor in
            if let hold = await repairs.enter(.structuralNormalization, priority: .automatic) {
                autoAdmitted = true
                repairs.leave(hold)
            }
        }
        await Task.yield()

        var revoked = false
        var tccCount = 0
        let environment = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: { try await repairs.drainAndHoldForExclusiveMaintenance() },
            releaseRepairLane: { repairs.leave($0) },
            isMoveInFlight: { false },
            isCoexistenceActiveNow: { false },
            restorePerAppHides: { _ in .nothingToRestore },
            revokeGrants: { revoked = true },
            onGrantsRevoked: {},
            clearLegacyDefaults: {},
            loadPendingNotice: { nil },
            savePendingNotice: { _ in },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { _ in tccCount += 1 },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { $0 },
            sleep: { try await Task.sleep(for: $0) }
        )

        let resetTask = Task { @MainActor in
            try await MaintenanceTools.resetAppPermissions(environment: environment)
        }
        await Task.yield()
        // While reset is waiting on activeMove, overlapping reset or openRecovery is refused cleanly.
        #expect(session.activeExclusiveOperation == .resettingPermissions)
        await #expect(throws: MaintenanceTools.ToolError.maintenanceOperationInProgress) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: environment)
        }
        await #expect(throws: MaintenanceTools.ToolError.maintenanceOperationInProgress) {
            try await NativeVisibilityRecoveryLaunch.openRecovery(session: session)
        }

        // Cancelling the reset while waiting for the active move must throw and roll back without revoking.
        resetTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await resetTask.value
        }
        repairs.endMove(activeMove)
        await queuedAuto.value

        #expect(placementRetries == 1)
        #expect(!autoAdmitted, "queued automatic repair waiters must be dropped when reset starts")
        #expect(!revoked)
        #expect(tccCount == 0)
        #expect(session.activeExclusiveOperation == nil)
        #expect(!mechanism.hasStandDown(.resettingPermissions))
        #expect(mechanism.standDownReason == nil)
    }

    @Test("Coexistence transitions and legacy resume() never overwrite or clear reset stand-down")
    @MainActor
    func coexistenceTransitionDuringResetOrAfterTCCFailureNeverClearsResetStandDown() async throws {
        let (control, root, _) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)

        mechanism.standDown(cause: .resettingPermissions, reason: MaintenanceTools.resettingPermissionsReason)
        mechanism.standDown(cause: .accessibilityRevoked, reason: "Accessibility revoked")
        // Legacy resume() must clear only .custom causes (Carbon #4).
        mechanism.standDown(because: "custom-cause")
        mechanism.resume()
        #expect(mechanism.hasStandDown(.resettingPermissions))
        #expect(mechanism.hasStandDown(.accessibilityRevoked))
        #expect(mechanism.standDownReason == MaintenanceTools.resettingPermissionsReason)

        // Conflicting manager appears and then quits: reset stand-down stays active throughout.
        session.runningApplicationsForCoexistence = { [("com.surteesstudios.Bartender", "Bartender", false)] }
        session.checkCoexistence()
        #expect(mechanism.hasStandDown(.coexistence))
        #expect(mechanism.standDownReason == MaintenanceTools.resettingPermissionsReason)

        session.runningApplicationsForCoexistence = { [] }
        await session.checkCoexistence()?.value
        #expect(!mechanism.hasStandDown(.coexistence))
        #expect(mechanism.hasStandDown(.resettingPermissions))
        #expect(mechanism.standDownReason == MaintenanceTools.resettingPermissionsReason)

        // Rollback after Step 3/4 failure preserves an intervening .coexistence stand-down with zero nil flicker.
        mechanism.resume(cause: .resettingPermissions)
        mechanism.resume(cause: .accessibilityRevoked)
        var observedReasons: [String?] = []
        mechanism.onStateChange = { [unowned mechanism] in observedReasons.append(mechanism.standDownReason) }
        session.runningApplicationsForCoexistence = { [("com.surteesstudios.Bartender", "Bartender", false)] }

        let env = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: { nil },
            releaseRepairLane: { _ in },
            isMoveInFlight: { false },
            isCoexistenceActiveNow: { true },
            restorePerAppHides: { isCoexistenceActive in
                #expect(isCoexistenceActive())
                return .blockedByCoexistence(bundleIDs: ["com.example.hidden"])
            },
            revokeGrants: {},
            onGrantsRevoked: {},
            clearLegacyDefaults: {},
            loadPendingNotice: { nil },
            savePendingNotice: { _ in },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { _ in },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { $0 },
            sleep: { _ in }
        )
        await #expect(throws: MaintenanceTools.ToolError.perAppRestoreBlockedByCoexistence(["com.example.hidden"])) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: env)
        }
        #expect(!mechanism.hasStandDown(.resettingPermissions))
        #expect(mechanism.hasStandDown(.coexistence))
        #expect(!observedReasons.contains(nil), "intervening coexistence stand-down must survive rollback without nil flicker")
    }

    @Test("Coexistence blocks writing shared journal when eligible hides exist, but allows grant revoke when none exist")
    @MainActor
    func resetPermissionsHonorsCoexistenceBeforeWritingSharedJournal() async throws {
        let tracked = try TrackedApplications(pairs: [
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.hidden")])]),
                value: .dictionary(["isAllowed": .bool(false)])
            ),
        ]).plist()
        let prefs = InMemoryPreferences([.controlCenter(home: "/tmp"): [TrackedApplications.preferenceKey: tracked]])
        let (control, root, home) = try Self.makeControl(preferences: prefs)
        defer { try? FileManager.default.removeItem(at: root) }
        try prefs.write(tracked, forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: home))
        try control.journal.update { journal in
            journal.recordTrackedWrite(bundleID: "com.example.hidden", previous: true, written: false, temporary: false)
        }
        let mechanism = MenuBarMechanism(testing: control)

        // Coexistence active + eligible hides + usable grant -> blocked without writing.
        let blocked = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { true }, hasTrackedGrantOverride: true)
        #expect(blocked == .blockedByCoexistence(bundleIDs: ["com.example.hidden"]))
        let stillHidden = try TrackedApplications(plist: prefs.externalRead(TrackedApplications.preferenceKey, in: .controlCenter(home: home)))
        #expect(stillHidden.isAllowed(bundleID: "com.example.hidden") == false)

        // When no eligible hides exist, coexistence does not block revoking this build's own grants.
        try control.journal.update { $0.removeTracked(keys: ["com.example.hidden"]) }
        let empty = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { true }, hasTrackedGrantOverride: true)
        #expect(empty == .nothingToRestore)
    }

    @Test("Per-app restore switches on only Rebrab hides within TestingWriteScope and verifies postcondition")
    @MainActor
    func resetPermissionsPerAppRestoreHandlesMixedEntriesPolicySkipVerificationFailureAndScope() async throws {
        let tracked = try TrackedApplications(pairs: [
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.scoped")])]),
                value: .dictionary(["isAllowed": .bool(false)])
            ),
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.outofscope")])]),
                value: .dictionary(["isAllowed": .bool(false)])
            ),
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.startedoff")])]),
                value: .dictionary(["isAllowed": .bool(false)])
            ),
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.temp")])]),
                value: .dictionary(["isAllowed": .bool(true)])
            ),
        ]).plist()
        let prefs = InMemoryPreferences()
        let (control, root, home) = try Self.makeControl(preferences: prefs)
        defer { try? FileManager.default.removeItem(at: root) }
        try prefs.write(tracked, forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: home))
        try control.journal.update { journal in
            journal.recordTrackedWrite(bundleID: "com.example.scoped", previous: true, written: false, temporary: false)
            journal.recordTrackedWrite(bundleID: "com.example.outofscope", previous: true, written: false, temporary: false)
            journal.recordTrackedWrite(bundleID: "com.example.startedoff", previous: false, written: false, temporary: false)
            journal.recordTrackedWrite(bundleID: "com.example.temp", previous: true, written: false, temporary: true)
        }

        let mechanism = MenuBarMechanism(testing: control)
        let result = try await TestingWriteScope.$locations.withValue(["com.example.scoped"]) {
            try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: true)
        }
        #expect(result == .restored(bundleIDs: ["com.example.scoped"], replayedCount: 1))

        let afterTracked = try TrackedApplications(plist: prefs.externalRead(TrackedApplications.preferenceKey, in: .controlCenter(home: home)))
        #expect(afterTracked.isAllowed(bundleID: "com.example.scoped") == true)
        #expect(afterTracked.isAllowed(bundleID: "com.example.outofscope") == false, "out-of-scope hide must stay untouched")
        #expect(afterTracked.isAllowed(bundleID: "com.example.startedoff") == false, "started-false entry must stay untouched")

        // Pure postcondition verification catches keptInJournal AND any eligible app still reading false (Carbon #5).
        let stillOffTracked = TrackedApplications(pairs: [
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.stuck")])]),
                value: .dictionary(["isAllowed": .bool(false)])
            ),
        ])
        let keptOutcome = AppAllowanceStore.RestoreOutcome(replayed: [], skipped: [], keptInJournal: ["com.example.kept"])
        #expect(
            MenuBarMechanism.unresolvedPerAppHidesAfterReset(
                eligible: ["com.example.kept"],
                outcome: keptOutcome,
                afterJournal: Journal(),
                afterTracked: TrackedApplications(pairs: [])
            ) == ["com.example.kept"]
        )
        let silentSkipOutcome = AppAllowanceStore.RestoreOutcome(replayed: [], skipped: [])
        #expect(
            MenuBarMechanism.unresolvedPerAppHidesAfterReset(
                eligible: ["com.example.stuck"],
                outcome: silentSkipOutcome,
                afterJournal: Journal(),
                afterTracked: stillOffTracked
            ) == ["com.example.stuck"]
        )
    }

    @Test("Without a usable tracked grant, Reset Permissions still revokes grants, runs tccutil, and reports remaining hides")
    @MainActor
    func resetPermissionsWithNoUsableTrackedGrantRevokesAndReportsRemainingHides() async throws {
        let (control, root, home) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try Self.seedGrantFiles(in: home)
        try control.grants.store(pickedURL: files.table, for: .table)
        try control.grants.store(pickedURL: files.tracked, for: .tracked)
        try control.journal.update { journal in
            journal.recordTrackedWrite(bundleID: "com.example.hidden", previous: true, written: false, temporary: false)
        }

        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }
        var tccCalls = [[String]]()
        var savedNotice: PendingPermissionResetNotice?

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
            revokeGrants: { try await mechanism.revokePickedFileGrants() },
            onGrantsRevoked: {},
            clearLegacyDefaults: {},
            loadPendingNotice: { savedNotice },
            savePendingNotice: { savedNotice = $0 },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { tccCalls.append($0) },
            hasFullDiskAccess: { true },
            displayNameForBundleID: { $0 == "com.example.hidden" ? "HiddenFixture" : $0 },
            sleep: { _ in }
        )

        let message = try await MaintenanceTools.resetAppPermissions(environment: env)
        #expect(!FileManager.default.fileExists(atPath: control.grants.fileURL.path))
        #expect(tccCalls.count == 2)
        #expect(message.contains("HiddenFixture"))
        #expect(message.contains("Restore Missing Items"))
        #expect(message.contains("Full Disk Access"))
        #expect(savedNotice == PendingPermissionResetNotice(
            hiddenAppNames: ["HiddenFixture"],
            unreadableJournal: false,
            hiddenBundleIDs: ["com.example.hidden"]
        ))
    }

    @Test("Quarantined, corrupt, newer-version, and unreadable journals abort with usable grant and defer without grant")
    @MainActor
    func resetPermissionsHandlesQuarantinedAndNewerJournalByGrantAvailability() async throws {
        // 1. Corrupt journal on disk (still in place under read-only inspection, distinct from already-quarantined)
        do {
            let (control, root, _) = try Self.makeControl()
            defer { try? FileManager.default.removeItem(at: root) }
            try Data("corrupt-json".utf8).write(to: control.journal.url)
            let mechanism = MenuBarMechanism(testing: control)
            let blocked = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: true)
            guard case .blockedByUnreadableJournal(.corrupt, _) = blocked else {
                Issue.record("Expected blockedByUnreadableJournal(.corrupt), got \(blocked)")
                return
            }
            let errorText = MaintenanceTools.ToolError.perAppRestoreBlockedByJournal(.corrupt, "bad").errorDescription ?? ""
            #expect(errorText.contains("damaged") && !errorText.contains("moved aside"))
            let deferred = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: false)
            #expect(deferred == .deferredUnreadableJournal(.corrupt))
        }

        // 1b. Previously quarantined journal file beside journal.json
        do {
            let (control, root, _) = try Self.makeControl()
            defer { try? FileManager.default.removeItem(at: root) }
            let quarantineFile = root.appendingPathComponent("journal.corrupt-2026-01-01.json")
            try Data("quarantined".utf8).write(to: quarantineFile)
            let mechanism = MenuBarMechanism(testing: control)
            let blocked = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: true)
            guard case .blockedByUnreadableJournal(.quarantined, _) = blocked else {
                Issue.record("Expected blockedByUnreadableJournal(.quarantined), got \(blocked)")
                return
            }
            let deferred = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: false)
            #expect(deferred == .deferredUnreadableJournal(.quarantined))
        }

        // 2. Newer-version journal
        do {
            let (control, root, _) = try Self.makeControl()
            defer { try? FileManager.default.removeItem(at: root) }
            try Data("{\"version\":999}".utf8).write(to: control.journal.url)
            let mechanism = MenuBarMechanism(testing: control)
            let blocked = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: true)
            guard case .blockedByUnreadableJournal(.newerVersion, _) = blocked else {
                Issue.record("Expected blockedByUnreadableJournal(.newerVersion), got \(blocked)")
                return
            }
            let deferred = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: false)
            #expect(deferred == .deferredUnreadableJournal(.newerVersion))
        }

        // 3. Non-JournalError read failure (EACCES -> CocoaError) counts as unreadable journal (Carbon #5)
        do {
            let (control, root, _) = try Self.makeControl()
            defer {
                chmod(control.journal.url.path, 0o600)
                try? FileManager.default.removeItem(at: root)
            }
            try Data("{}".utf8).write(to: control.journal.url)
            #expect(chmod(control.journal.url.path, 0o000) == 0)
            let mechanism = MenuBarMechanism(testing: control)
            let blocked = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: true)
            guard case .blockedByUnreadableJournal(.unreadable, _) = blocked else {
                Issue.record("Expected blockedByUnreadableJournal(.unreadable), got \(blocked)")
                return
            }
            let deferred = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: false)
            #expect(deferred == .deferredUnreadableJournal(.unreadable))
        }
    }

    @Test("Reset Permissions aborts before tccutil and rolls back stand-down when GrantStore revocation fails")
    @MainActor
    func resetPermissionsAbortsBeforeTCCWhenGrantRevokeFails() async throws {
        let (control, root, _) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }
        var tccCount = 0

        let env = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: { nil },
            releaseRepairLane: { _ in },
            isMoveInFlight: { false },
            isCoexistenceActiveNow: { false },
            restorePerAppHides: { _ in .nothingToRestore },
            revokeGrants: { throw GrantStoreError.unlinkFailed(errno: EACCES) },
            onGrantsRevoked: {},
            clearLegacyDefaults: {},
            loadPendingNotice: { nil },
            savePendingNotice: { _ in },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { _ in tccCount += 1 },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { $0 },
            sleep: { _ in }
        )

        await #expect(throws: MaintenanceTools.ToolError.self) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: env)
        }
        #expect(tccCount == 0)
        #expect(!mechanism.hasStandDown(.resettingPermissions))
        #expect(session.activeExclusiveOperation == nil)
    }

    @Test("Partial TCC failure keeps reset stand-down active, blocks new picks, and allows safe retry")
    @MainActor
    func resetPermissionsKeepsStandDownAndAllowsSafeRetryAfterPartialTCCFailure() async throws {
        let (control, root, home) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try Self.seedGrantFiles(in: home)
        try control.grants.store(pickedURL: files.table, for: .table)
        try control.grants.store(pickedURL: files.tracked, for: .tracked)

        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }
        let failSecondTCC = FixtureState(true)
        var callCount = 0

        let env = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: { nil },
            releaseRepairLane: { _ in },
            isMoveInFlight: { false },
            isCoexistenceActiveNow: { false },
            restorePerAppHides: { _ in .nothingToRestore },
            revokeGrants: { try await mechanism.revokePickedFileGrants() },
            onGrantsRevoked: {},
            clearLegacyDefaults: {},
            loadPendingNotice: { nil },
            savePendingNotice: { _ in },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { args in
                callCount += 1
                if failSecondTCC.value, args[1] == "ScreenCapture" {
                    throw MaintenanceTools.ToolError.commandFailed("tccutil", 1, "denied")
                }
            },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { $0 },
            sleep: { _ in }
        )

        await #expect(throws: MaintenanceTools.ToolError.self) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: env)
        }
        #expect(mechanism.hasStandDown(.resettingPermissions), "control must stay suspended after partial TCC failure")
        #expect(!mechanism.canRequestGrant(exclusiveOperation: session.activeExclusiveOperation), "grant picks stay blocked while half-reset")
        #expect(session.activeExclusiveOperation == nil, "exclusive gate releases so retry succeeds")
        #expect(!FileManager.default.fileExists(atPath: control.grants.fileURL.path))

        // Retry succeeds idempotently.
        failSecondTCC.value = false
        let message = try await MaintenanceTools.resetAppPermissions(environment: env)
        #expect(message == "Permissions cleared. Quitting…")
        #expect(callCount == 4)
    }

    @Test("Reset Permissions completes and rolls back cleanly when MenuBarControlSession never started")
    @MainActor
    func resetPermissionsWorksWhenControlSessionNeverStarted() async throws {
        let (control, root, _) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }
        #expect(session.controller == nil && session.appState == nil)

        let shouldFail = FixtureState(true)
        let env = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: { nil },
            releaseRepairLane: { _ in },
            isMoveInFlight: { false },
            isCoexistenceActiveNow: { false },
            restorePerAppHides: { _ in shouldFail.value ? .restoreFailed(detail: "boom") : .nothingToRestore },
            revokeGrants: { try await mechanism.revokePickedFileGrants() },
            onGrantsRevoked: {},
            clearLegacyDefaults: {},
            loadPendingNotice: { nil },
            savePendingNotice: { _ in },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { _ in },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { $0 },
            sleep: { _ in }
        )

        session.restorePendingPlacement = { [unowned session] _ in
            #expect(session.beginExclusiveOperation(.resettingPermissions))
        }
        await #expect(throws: MaintenanceTools.ToolError.perAppRestoreFailed("boom")) {
            _ = try await MaintenanceTools.resetAppPermissions(environment: env)
        }
        #expect(mechanism.standDownReason == nil)
        #expect(session.activeExclusiveOperation == .resettingPermissions, "rollback must not clear a new operator's slot")
        session.endExclusiveOperation(.resettingPermissions)

        shouldFail.value = false
        let message = try await MaintenanceTools.resetAppPermissions(environment: env)
        #expect(message == "Permissions cleared. Quitting…")
    }

    @Test("Reset Permissions leaves sibling build grants, unrelated defaults, and table journal entries untouched")
    @MainActor
    func resetPermissionsLeavesUnrelatedDefaultsOtherBuildsGrantsAndTableJournalUntouched() async throws {
        let (control, root, home) = try Self.makeControl()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try Self.seedGrantFiles(in: home)
        try control.grants.store(pickedURL: files.table, for: .table)

        let siblingDir = root.appendingPathComponent("sibling-build", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)
        let siblingGrants = GrantStore(directory: siblingDir, home: home, hasFullDiskAccess: { false })
        try siblingGrants.store(pickedURL: files.table, for: .table)

        try control.journal.update { journal in
            journal.recordTableWrite(
                before: PositionTable(raw: ["status:com.example.a::A": .real(10)]),
                changes: [PositionChange(key: ItemKey("status:com.example.a::A"), from: 10, to: 20)]
            )
        }

        let suiteName = ScratchDefaults.name("ResetUnrelated")
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { ScratchDefaults.remove(suiteName) }
        defaults.set(true, forKey: "RememberSearchQuery")
        defaults.set("perApp", forKey: MenuBarMechanism.modeDefaultsKey)
        defaults.set("bookmark-data", forKey: "Notch.shelf.items")
        defaults.set(Data([1]), forKey: MaintenanceTools.pickedFileBookmarkKeys[0])

        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [] }
        let env = MaintenanceTools.PermissionResetEnvironment(
            session: session,
            mechanism: mechanism,
            bundleIdentifier: "com.amanthanvi.rebrab.dev",
            drainRepairLane: { nil },
            releaseRepairLane: { _ in },
            isMoveInFlight: { false },
            isCoexistenceActiveNow: { false },
            restorePerAppHides: { isCoexistenceActive in
                try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: isCoexistenceActive, hasTrackedGrantOverride: true)
            },
            revokeGrants: { try await mechanism.revokePickedFileGrants() },
            onGrantsRevoked: {},
            clearLegacyDefaults: { MaintenanceTools.removePickedFileGrants(from: defaults) },
            loadPendingNotice: { nil },
            savePendingNotice: { _ in },
            logDeferredNotice: { _, _ in },
            runTCCUtil: { _ in },
            hasFullDiskAccess: { false },
            displayNameForBundleID: { $0 },
            sleep: { _ in }
        )

        _ = try await MaintenanceTools.resetAppPermissions(environment: env)
        #expect(!FileManager.default.fileExists(atPath: control.grants.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: siblingGrants.fileURL.path), "sibling build grants must stay intact")
        #expect(defaults.bool(forKey: "RememberSearchQuery"))
        #expect(defaults.string(forKey: MenuBarMechanism.modeDefaultsKey) == "perApp")
        #expect(defaults.string(forKey: "Notch.shelf.items") == "bookmark-data")
        let journalAfter = try control.journal.load()
        #expect(journalAfter.table.touched["status:com.example.a::A"] != nil, "order-table journal must stay intact")
    }
}
