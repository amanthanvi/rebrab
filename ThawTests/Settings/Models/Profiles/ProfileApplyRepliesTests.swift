//
//  ProfileApplyRepliesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// PRF-019 Stage 1 (#413), the second review round: what a trigger's waiting retry answers and when it goes, the
/// production before-apply backup, a settings-only apply stopping a swap, and reapplies that keep the apps running.
@MainActor
@Suite("Profile apply: replies, backups and reapplies", .serialized, .scratchDefaults, .barReadable)
struct ProfileApplyRepliesTests {
    typealias Harness = ProfileManagerFocusRestoreTests.Harness
    typealias Count = ProfileApplyReviewFixTests.Count

    @MainActor
    final class Recorded<Value> {
        var values: [Value] = []
    }

    // MARK: A trigger's waiting retry

    @Test("A refused manual pick cancels waiting trigger and Focus retries and leaves a new trigger free to apply", arguments: [
        ProfileApplyResult.Refusal.barUnreadableBeforeBackup, .missingGrant,
    ])
    func refusedManualPickCancelsWaitingRetries(_ reason: ProfileApplyResult.Refusal) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let coordinator = setup.manager.applyCoordinator
        let previous = UUID()
        setup.manager.activeProfileID = previous
        let (first, replies, _) = await setup.startTriggerRefusedAsUnreadable()
        let trigger = try #require(first.origin.automaticKey)
        let focus = coordinator.episodes.key(for: setup.profile.id, source: .focus, condition: "Work")
        let automatic = await ProfileApplication.$testInput.withValue(.unreadableBar(in: setup.backups)) {
            await setup.apply(origin: .automatic(focus))
        }
        try #require(automatic.retryPending && coordinator.pendingRetry(for: trigger) == first && replies.values.isEmpty)

        let manual = Profile(name: "Personal", content: setup.profile.content)
        let input = ProfileApplication.TestInput.unreadableBar(in: setup.backups) {
            reason == .missingGrant ? .missingGrant : nil
        }
        let refused = await ProfileApplication.$testInput.withValue(input) {
            await setup.manager.applyProfile(manual, to: setup.world.appState, origin: .manual(.profilesPage)).value
        }
        #expect(refused.layout == .refused(reason) && refused.settings == .untouched && !refused.retryPending)
        let notice = try #require(coordinator.notice)
        #expect(notice.attemptID == refused.attemptID && notice.profileID == manual.id && notice.canApplyAgain)
        #expect(notice.message == refused.notice && !notice.message.contains("It will try again"))
        #expect(coordinator.pendingRetry(for: trigger) == nil && coordinator.pendingRetry(for: focus) == nil)
        try #require(replies.values.count == 1)
        #expect(replies.values[0].layout == .superseded && replies.values[0].attemptID == first.attemptID)
        #expect(!coordinator.retryAtReadableSettle())
        #expect(setup.manager.activeProfileID == previous && coordinator.notice == notice)

        let next = ProfileApplyEpisode.Key(profileID: setup.profile.id, source: .trigger, conditionGeneration: UUID())
        let applied = await ProfileApplication.$testInput.withValue(.admitting(backupsIn: setup.backups)) {
            await setup.apply(origin: .automatic(next))
        }
        #expect(applied.fullyApplied && setup.manager.activeProfileID == setup.profile.id)
        #expect(replies.values.count == 1)
    }

    @Test("Turning Profiles off answers the waiting trigger once, superseded, with nothing changed")
    func profilesOffAnswersTheWaitingTrigger() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (first, replies, captures) = await setup.startTriggerRefusedAsUnreadable()
        #expect(first.retryPending && first.settings == .untouched)
        Defaults.set(false, forKey: .profilesEnabled)
        setup.manager.profilesFeatureChanged()
        Defaults.set(true, forKey: .profilesEnabled)
        try #require(replies.values.count == 1)
        let reply = replies.values[0]
        #expect(reply.layout == .superseded && reply.settings == .untouched && !reply.retryPending)
        #expect(reply.attemptID == first.attemptID)
        #expect(!setup.manager.applyCoordinator.retryAtReadableSettle(), "the retry went with Profiles off")
        #expect(captures.value == 1)
    }

    @Test("A trigger's retry goes at the window Triggers waits for, with one superseded reply; another source's stays")
    func triggerRetryExpiresAtTheWindow() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        setup.manager.applyCoordinator.triggerRetryWindow = .milliseconds(20)
        let (first, replies, captures) = await setup.startTriggerRefusedAsUnreadable()
        #expect(first.retryPending)
        for _ in 0 ..< 200 where replies.values.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(replies.values.count == 1)
        #expect(replies.values[0].layout == .superseded && replies.values[0].settings == .untouched)
        #expect(!setup.manager.applyCoordinator.retryAtReadableSettle())
        #expect(captures.value == 1, "nothing applied after the window")

        let display = setup.manager.applyCoordinator.episodes.key(for: setup.profile.id, source: .display, condition: "test-display")
        _ = await ProfileApplication.$testInput.withValue(.unreadableBar(in: setup.backups)) {
            await setup.manager.applyProfile(setup.profile, to: setup.world.appState, origin: .automatic(display)).value
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(setup.manager.applyCoordinator.pendingRetry(for: display) != nil, "only a trigger's retry has the window")
        setup.manager.applyCoordinator.discardReadableRetries()
    }

    @Test("Triggers stopping or disconnecting drops its waiting retry without a reply; another module doesn't")
    func triggersGoneDropsItsRetry() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (first, replies, _) = await setup.startTriggerRefusedAsUnreadable()
        let key = try #require(first.origin.automaticKey)
        let gone = Count()
        let previous = ProfileSwitchAnnouncer.triggersGone
        defer { ProfileSwitchAnnouncer.triggersGone = previous }
        ProfileSwitchAnnouncer.triggersGone = {
            gone.value += 1
            setup.manager.applyCoordinator.discardTriggerRetriesSilently()
        }
        ProfileSwitchAnnouncer.peerDidDisconnect(.widgets)
        #expect(gone.value == 0 && setup.manager.applyCoordinator.pendingRetry(for: key) != nil)
        ProfileSwitchAnnouncer.peerDidDisconnect(.triggers)
        #expect(gone.value == 1 && setup.manager.applyCoordinator.pendingRetry(for: key) == nil)
        #expect(replies.values.isEmpty, "a reply would open the module's URL")
        ProfileSwitchAnnouncer.disconnect(module: .triggers)
        #expect(gone.value == 2)
    }

    // MARK: The production before-apply backup (B-3)

    @Test("An arrangement apply asks for its own before-apply backup, saved with a lease the notice holds")
    func arrangementApplyTakesItsOwnBackup() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let requests = LayoutBackups.BackupRequests()
        let result = await LayoutBackups.$asked.withValue(requests) {
            await ProfileApplication.$testInput.withValue(.admitting(backupsIn: setup.backups, verdict: .unverified(limits: []))) {
                await setup.apply(origin: .manual(.profilesPage))
            }
        }
        #expect(requests.reasons == [.beforeProfileApply])
        let url = try #require(result.backupURL)
        #expect(LayoutBackups.load(url, in: setup.backups) != nil)
        #expect(await LayoutBackups.BackupWriter.shared.isSpared(url), "the notice holds the backup's lease")
        await setup.manager.applyCoordinator.dismissNotice(for: result.attemptID)
        #expect(await !LayoutBackups.BackupWriter.shared.isSpared(url))
    }

    @Test("Without the drawn bar a profile apply's backup isn't saved, so the apply is refused before any effect")
    func arrangementBackupNeedsTheDrawnBar() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let requests = LayoutBackups.BackupRequests()
        let result = await LayoutBackups.$asked.withValue(requests) {
            await ProfileApplication.$testInput.withValue(.unreadableBar(in: setup.backups)) {
                await setup.apply(origin: .manual(.profilesPage))
            }
        }
        #expect(requests.reasons == [.beforeProfileApply])
        #expect(result.layout == .refused(.barUnreadableBeforeBackup) && result.settings == .untouched)
        #expect(LayoutBackups.list(in: setup.backups).isEmpty)
    }

    // MARK: A settings-only apply stops a swap (lead's ruling)

    @Test("A settings-only apply stops an in-flight swap; an arrangement refused before its effects doesn't")
    func settingsOnlyApplyStopsASwap() async throws {
        let setup = try Setup(arranged: false)
        defer { setup.cleanUp() }
        let swap = setup.world.appState.menuBarManager.swap
        defer {
            swap.landing?.cancel()
            swap.landing = nil
        }
        swap.landing = Task { try? await Task.sleep(for: .seconds(60)) }
        let before = swap.generation
        let applied = await setup.apply(origin: .manual(.profilesPage))
        #expect(applied.layout == .notRequested)
        #expect(swap.generation == before + 1 && swap.landing == nil)

        setup.arrange()
        swap.landing = Task { try? await Task.sleep(for: .seconds(60)) }
        let refusedAt = swap.generation
        let refusing = ProfileApplication.TestInput(preflight: { .missingGrant }, backupFolder: setup.backups)
        let refused = await ProfileApplication.$testInput.withValue(refusing) {
            await setup.apply(origin: .manual(.profilesPage))
        }
        #expect(refused.layout == .refused(.missingGrant))
        #expect(swap.generation == refusedAt && swap.landing != nil)
    }

    // MARK: Reapplies keep the apps running (lead's ruling)

    @Test("A spacing or settle reapply never restarts apps; a Space switch may")
    func reappliesNeverRestartApps() async throws {
        let harness = try Harness(seeding: ["P", "S"])
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        let present = ProfileSwitchConfirmation.present, inFront = ProfileSwitchConfirmation.isSettingsInFront
        defer {
            ProfileSwitchConfirmation.present = present
            ProfileSwitchConfirmation.isSettingsInFront = inFront
        }
        ProfileSwitchConfirmation.present = { harness.shown.append($0) }
        ProfileSwitchConfirmation.isSettingsInFront = { false }
        harness.manager.activeProfileID = harness.id("P")
        let reapplies = Recorded<Bool>()
        await ProfileManager.$reapplyRecorder.withValue({ reapplies.values.append($1) }) {
            harness.manager.reapplyActiveProfile()
            await harness.settle()
            harness.manager.reapplyActiveProfile(source: .settle)
            await harness.settle()
        }
        #expect(reapplies.values == [false, false])

        harness.manager.setAssociatedSpace(key: "space-B", forProfileID: harness.id("S"))
        let switches = Recorded<Bool>()
        await ProfileManager.$automaticSwitchRecorder.withValue({ switches.values.append($1) }) {
            harness.spaceKey = "space-B"
            await harness.manager.checkSpaceAndAutoSwitch()
            await harness.settle()
        }
        #expect(switches.values == [true], "the recorder sees a switch that may restart apps")
    }

    // MARK: Support

    @MainActor
    final class Setup {
        let world = LayoutEditorWorld()
        let folder: URL
        /// Where the before-apply backups go: a folder of their own, so a listing sees only them.
        var backups: URL { folder.appending(path: "Backups", directoryHint: .isDirectory) }
        let manager: ProfileManager
        private(set) var profile: Profile

        init(arranged: Bool = true) throws {
            world.appState.itemManager.appState = world.appState
            world.appState.menuBarManager.sectionController = RecordingSectionController(order: [:])
            folder = try ProfileTestDirectory.make(seeding: [])
            manager = ProfileManager(profilesDirectory: folder)
            manager.place = { ("test-space", "test-display") }
            let id = try manager.saveProfile(name: "Work", from: world.appState)
            profile = try manager.loadProfile(id: id)
            if arranged { arrange() }
        }

        func arrange() {
            profile.menuBarLayout.itemOrder = ["visible": ["com.example.target:Target"]]
        }

        func apply(origin: ProfileApplyOrigin) async -> ProfileApplyResult {
            await ProfileManager.$spacingApplyForTesting.withValue({ .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: []) }) {
                await manager.applyProfile(profile, to: world.appState, origin: origin).value
            }
        }

        /// A trigger's apply refused because the bar can't be read for its backup, with its retry's replies recorded.
        func startTriggerRefusedAsUnreadable() async -> (ProfileApplyResult, Recorded<ProfileApplyResult>, Count) {
            let replies = Recorded<ProfileApplyResult>()
            let captures = Count()
            var input = ProfileApplication.TestInput.unreadableBar(in: backups)
            input.beforeBackup = { captures.value += 1 }
            let key = ProfileApplyEpisode.Key(profileID: profile.id, source: .trigger, conditionGeneration: UUID())
            let options = ProfileApplication.Options(origin: .automatic(key), onReadableRetryCompletion: { replies.values.append($0) })
            let first = await ProfileApplication.$testInput.withValue(input) {
                await ProfileApplication(manager: manager, appState: world.appState).start(profile, options: options).value
            }
            return (first, replies, captures)
        }

        func cleanUp() {
            manager.applyCoordinator.discardReadableRetries(replying: false)
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

private extension ProfileApplyOrigin {
    var automaticKey: ProfileApplyEpisode.Key? {
        if case let .automatic(key) = self { key } else { nil }
    }
}
