//
//  LayoutBackupsRoundFourTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// Council round 4 on #33: Rebuild refuses without a bar read and commits the record as it is in the lane, a hosted
/// change saves no backup into the host's folder, the writer saves only backups it would list, and round 3's nits.
@MainActor
@Suite(.serialized, .scratchDefaults)
struct LayoutBackupsRoundFourTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "LayoutBackupsRoundFourTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func backup(_ items: [String], at seconds: TimeInterval = 0) -> LayoutBackup {
        LayoutBackups.backup(
            itemSectionMap: [:], itemOrder: ["hidden": items], pinnedHidden: [], pinnedAlwaysHidden: [],
            table: nil, reason: .beforeProfileApply, build: "test", now: Date(timeIntervalSince1970: 1_800_000_000 + seconds)
        )
    }

    private func files(in folder: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    @Test("Reset and Import can save their arrangement when the drawn bar is unavailable; a profile apply's backup can't", arguments: [
        LayoutBackup.Reason.beforeImport, .beforeReset, .beforeProfileApply,
    ])
    func otherBackupReasonsDoNotRequireADrawnBar(reason: LayoutBackup.Reason) async throws {
        let world = LayoutEditorWorld()
        let item = LayoutEditorWorld.item("Keep")
        world.seat([item])
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let captured = await BarReadGate.$override.withValue(.init(trusted: true, steady: true)) {
            await LayoutBackups.makeBeforeWaiting(reason, appState: world.appState, in: directory, places: { _ in nil })
        }
        guard reason != .beforeProfileApply else {
            // The strict rule (B-3): a profile apply needs the drawn bar in its backup, so it saves nothing.
            if case .barUnreadable = captured {} else { Issue.record("expected an unreadable bar, got \(captured)") }
            #expect(files(in: directory).isEmpty)
            return
        }
        let url = try #require(captured.recoverableURL)
        let backup = try #require(LayoutBackups.load(url, in: directory))
        #expect(backup.reason == reason && backup.drawn == nil)
    }

    // MARK: Rebuild and Restore without a bar read (round 4, 1 and 3; round 5, 2 to 6)

    private func isBarUnreadable(_ error: LayoutBackups.RestoreError?) -> Bool {
        if case .barUnreadable = error { return true }
        return false
    }

    /// Calls body, returning the RestoreError it throws, if any.
    private func refusal(_ body: () async throws -> LayoutBackups.Outcome) async -> LayoutBackups.RestoreError? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error as? LayoutBackups.RestoreError
        }
    }

    /// Round 4, 1: without a bar read Rebuild can't tell a parked item from an overflowed one, so it refuses at once.
    /// Round 5, 2: a read that lists nothing, as an auto-hidden bar's does, is no read.
    @Test("Rebuild with an unreadable bar takes no backup, writes nothing and says it can't read the menu bar")
    func rebuildRefusesWithoutABarRead() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let appState = AppState()
        let controller = RecordingSectionController(order: [.visible: ["com.example.a:A"]])
        appState.menuBarManager.sectionController = controller
        let requests = LayoutBackups.BackupRequests()
        requests.seed = backup(["com.example.a:A"])
        let rebuild = { (places: [String: LayoutBackups.BarPlace]?) async -> LayoutBackups.RestoreError? in
            await refusal {
                try await LayoutBackups.$asked.withValue(requests) {
                    try await LayoutBackups.rebuild(appState: appState, folder: folder, preflight: {}, places: { _ in places })
                }
            }
        }
        #expect(isBarUnreadable(await rebuild(nil)))
        #expect(requests.reasons.isEmpty, "no backup was asked for")
        #expect(files(in: folder).isEmpty, "no backup was written")
        #expect(controller.commitScopes.isEmpty, "nothing was committed or written")

        // With a bar read the same Rebuild goes on: it backs up, then the lane (refused here) supersedes it.
        let lane = LayoutApplyReport.LaneRefusal()
        let readable = await LayoutApplyReport.$laneRefusal.withValue(lane) { await rebuild([:]) }
        #expect(readable == .cancelled)
        #expect(requests.reasons == [.beforeRebuild])
        #expect(files(in: folder).count == 1)
        // Round 4, 2: the apply reached the lane carrying Rebuild's deferred edit, which names nothing on this bar and
        // lists no Apple item, and commits the record.
        #expect(lane.sources == [.rebuildSavedLayout])
        let carried = try #require(lane.overrides.first.flatMap { $0 })
        let inLane = try #require(carried())
        #expect(inLane.edit?.moved.isEmpty == true && inLane.edit?.apple.listed.isEmpty == true)
        #expect(inLane.itemOrder == ["visible": ["com.example.a:A"]])
    }

    /// Round 5, 2: an auto-hidden bar's read succeeds and lists nothing; a cached copy of it would be reused too.
    @Test("A bar read that lists nothing places nothing, and isn't kept for the next read")
    func anEmptyReadIsNoRead() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        let mechanism = MenuBarMechanism(testing: control)
        #expect(LayoutBackups.barPlaces(of: [], mechanism: mechanism) == nil)
        #expect(LayoutBackups.barPlaces(of: [], mechanism: mechanism) == nil, "and again: nothing is kept")
    }

    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot { MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) }
        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    /// Round 5, 3: the bar was readable when Rebuild was asked for and isn't by the time it holds the lane.
    @Test("Rebuild whose bar can't be read once it holds the lane arms, commits and writes nothing, and says why")
    func rebuildRefusesInTheLane() async {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let appState = AppState()
        let controller = RecordingSectionController(order: [.visible: ["com.example.a:A"]])
        appState.menuBarManager.sectionController = controller
        let manager = appState.itemManager
        manager.pinnedHiddenBundleIDs = ["com.example.pinned"]
        let reads = ReadCount()
        // Its backup seeded and saved (wringer 03#6), so it reaches the lane and reads no places for the backup.
        let result = await refusal {
            try await LayoutBackups.withTestPreimage {
                try await LayoutBackups.rebuild(appState: appState, folder: folder, preflight: {}) { _ in
                    reads.value += 1
                    return reads.value == 1 ? [:] : nil
                }
            }
        }
        #expect(isBarUnreadable(result))
        #expect(reads.value == 2, "read at request time and in the lane")
        #expect(controller.commitScopes.isEmpty, "nothing committed or written")
        #expect(manager.activeProfileLayout == nil && !manager.isApplyingProfileLayout, "nothing armed")
        #expect(manager.pinnedHiddenBundleIDs == ["com.example.pinned"])
        #expect(LayoutBackups.RestoreError.barUnreadable(hidden: false).errorDescription == "Rebrab can’t read the menu bar right now. Nothing was changed.")
    }

    @MainActor
    private final class ReadCount {
        var value = 0
    }

    /// Round 5, 6: under a hidden bar the refusal says how to fix it.
    @Test("The refusal under a hidden bar names the setting that hides it")
    func theHiddenBarMessage() {
        let hidden = LayoutBackups.RestoreError.barUnreadable(hidden: true).errorDescription ?? ""
        #expect(hidden.hasPrefix("Rebrab can’t read the menu bar while it’s hidden."))
        #expect(hidden.contains("Settings › Displays › Spaces") && hidden.contains("System Settings › Menu Bar"))
    }

    /// Round 5, 4: Restore refused nothing without a bar read, and the writer's own read would then see no item drawn.
    @Test("Restore with an unreadable bar saves no backup and writes nothing")
    func restoreRefusesWithoutABarRead() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try #require(try LayoutBackups.save(backup(["com.example.a:A"]), in: folder))
        let appState = AppState()
        let controller = RecordingSectionController()
        appState.menuBarManager.sectionController = controller
        let requests = LayoutBackups.BackupRequests()
        requests.seed = backup(["com.example.b:B"])
        let result = await refusal {
            try await LayoutBackups.$asked.withValue(requests) {
                try await LayoutBackups.restore(url, appState: appState, folder: folder, preflight: {}) { _ in nil }
            }
        }
        #expect(isBarUnreadable(result))
        #expect(requests.reasons.isEmpty && files(in: folder) == [url.lastPathComponent], "no backup")
        #expect(controller.commitScopes.isEmpty)
        #expect(await !LayoutBackups.BackupWriter.shared.isSpared(url))
        // In the lane too: the restore's layout is nil once its bar can't be read.
        #expect(LayoutBackups.restoreLayout(backup(["com.example.a:A"]), appState: appState) { _ in nil }() == nil)
    }

    /// Round 4, 3 and round 5, 5: Rebuild read the record and the pins at request time and armed those, undoing a
    /// Layout edit or a pin made while it waited for the lane.
    @Test("Rebuild arms the record and the pins as they are once the apply holds the lane, not as they were asked for")
    func rebuildTakesTheRecordAndPinsInTheLane() async {
        let appState = AppState()
        let requested = ["com.example.a:A", "com.example.b:B"]
        let controller = RecordingSectionController(order: [.visible: requested])
        appState.menuBarManager.sectionController = controller
        let manager = appState.itemManager
        manager.pinnedHiddenBundleIDs = ["com.example.older"]
        let deferred = LayoutBackups.rebuildEdit(appState: appState) { _ in [:] }
        // A Layout edit and a pin land while Rebuild waits for the lane.
        let newer = ["com.example.b:B", "com.example.a:A", "com.example.c:C"]
        controller.sectionItemOrder = [.visible: newer]
        controller.sectionAssignment = Dictionary(uniqueKeysWithValues: newer.map { ($0, .visible) })
        manager.pinnedHiddenBundleIDs = ["com.example.newer"]
        // AppState() leaves the item manager unattached, so the apply stops once it has armed what it read in the lane.
        _ = await manager.applyProfileLayout(
            pinnedHidden: ["com.example.older"], pinnedAlwaysHidden: [], sectionOrder: ["visible": requested],
            itemSectionMap: Dictionary(uniqueKeysWithValues: requested.map { ($0, "visible") }), itemOrder: ["visible": requested],
            override: deferred
        )
        #expect(manager.activeProfileLayout?.itemOrder == ["visible": newer], "the record armed is the newer one")
        #expect(manager.savedSectionOrder["visible"] == newer)
        #expect(manager.pinnedHiddenBundleIDs == ["com.example.newer"], "the newer pin is kept")
    }

    /// Round 5, 7: an apply with no order arms the profile state and then skips, so Rebuild says there's nothing to
    /// rebuild rather than that the bar already matches.
    @Test("Rebuild of a record with sections but no order says there's no saved layout, and asks for no backup")
    func anEmptyOrderHasNoLayoutToRebuild() async {
        let appState = AppState()
        let controller = RecordingSectionController()
        controller.sectionAssignment = ["com.example.a:A": .visible]
        appState.menuBarManager.sectionController = controller
        let requests = LayoutBackups.BackupRequests()
        let result = await refusal {
            try await LayoutBackups.$asked.withValue(requests) {
                try await LayoutBackups.rebuild(appState: appState, folder: folder(), preflight: {}) { _ in [:] }
            }
        }
        #expect(result == .noSavedLayout)
        #expect(requests.reasons.isEmpty)
    }

    // MARK: Saves (items 5 and 10)

    /// Item 5: a hosted ⌘U run is the developer's own build; a change it makes with no folder saves nothing there.
    @Test("While a test hosts the app, a change given no folder leaves the real backups folder untouched")
    func hostedChangesLeaveTheRealFolderAlone() async throws {
        try #require(TestHosting.isActive(environment: ProcessInfo.processInfo.environment), "this test runs hosted")
        let real = LayoutBackups.directory()
        let before = files(in: real)
        let requests = LayoutBackups.BackupRequests()
        // A layout no backup has, so a save that wasn't skipped would write a file.
        requests.seed = backup(["com.example.hosted:\(UUID().uuidString)"])
        let appState = AppState()
        let waited = await LayoutBackups.$asked.withValue(requests) {
            LayoutBackups.makeBefore(.beforeProfileApply, appState: appState)
            return await LayoutBackups.makeBeforeWaiting(.beforeRestore, appState: appState, in: nil)
        }
        await LayoutBackups.BackupWriter.shared.flush()
        let after = files(in: real)
        // Put back anything a broken check wrote, before failing.
        for name in after.subtracting(before) {
            try? FileManager.default.removeItem(at: real.appending(path: name))
        }
        #expect(requests.reasons == [.beforeProfileApply, .beforeRestore], "both changes asked")
        #expect(waited.recoverableURL == nil)
        #expect(after == before)
    }

    /// Item 10: a backup that would never be listed took a slot in the ring, pruning a good one.
    @Test("The writer saves only a backup it would list")
    func theWriterSavesOnlyListableBackups() async {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var unlisted = backup(["com.example.a:A"])
        unlisted.itemOrder = [:]
        #expect(unlisted.itemCount > 0 && !LayoutBackups.validate(unlisted))
        #expect(await LayoutBackups.BackupWriter.shared.save(unlisted, reason: .beforeRebuild, in: folder).recoverableURL == nil)
        #expect(files(in: folder).isEmpty)
        #expect(await LayoutBackups.BackupWriter.shared.save(backup(["com.example.a:A"]), reason: .beforeRebuild, in: folder).recoverableURL != nil)
    }

    // MARK: Round 3's nits (item 12)

    @Test("A backup whose items have no order fails validation")
    func anEmptyOrderFailsValidation() {
        var empty = backup(["com.example.a:A"])
        #expect(LayoutBackups.validate(empty))
        empty.itemOrder = [:]
        #expect(empty.itemCount == 1)
        #expect(!LayoutBackups.validate(empty))
    }

    /// Dates are stored to the second; backups saved in the same second are told apart by file name.
    @Test("Backups of the same second are listed and pruned by file name, the greatest as the newest")
    func sameSecondBackupsTieOnTheFileName() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0 ..< 5 {
            _ = try #require(try LayoutBackups.save(backup(["com.example.a:A\(index)"]), in: folder))
        }
        let names = files(in: folder)
        #expect(names.count == 5)
        let greatest = try #require(names.max())
        #expect(LayoutBackups.list(in: folder).map(\.url.lastPathComponent) == names.sorted(by: >))
        LayoutBackups.prune(folder, ring: .user, keeping: 1)
        #expect(files(in: folder) == [greatest])
    }

    /// macOS touches a bundle's dates as it launches it: a change within 5 s of the launch isn't an update.
    @Test("An app changed on disk within 5 s of its launch isn't reported as updated since it started")
    func theLaunchGraceIsFiveSeconds() {
        let launched = Date(timeIntervalSince1970: 1_800_000_000)
        let app = { (name: String, after: TimeInterval) in
            MacOSChecklist.App(
                bundleID: "com.example.\(name)", name: name, bundlePath: "/Applications/\(name).app",
                launchDate: launched, bundleModified: launched + after, hasItems: true
            )
        }
        let findings = MacOSChecklist.findings(
            rebrabPath: "/Applications/Rebrab.app", apps: [app("AtLaunch", 5), app("Later", 5.5)], itemsKnown: true, switchedOff: [],
            ownBundleID: "com.rebrab.test"
        )
        #expect(MacOSChecklist.launchGrace == 5)
        #expect(findings.first { $0.check == .updatedSinceLaunch }?.apps == ["Later"])
    }
}
