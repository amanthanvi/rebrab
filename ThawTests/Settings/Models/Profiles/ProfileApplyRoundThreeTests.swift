//
//  ProfileApplyRoundThreeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// PRF-019 Stage 1 (#413).
@MainActor
@Suite("Profile apply: review round three", .serialized, .scratchDefaults, .barReadable)
struct ProfileApplyRoundThreeTests {
    typealias Harness = ProfileManagerFocusRestoreTests.Harness
    typealias Setup = ProfileApplyRepliesTests.Setup

    // MARK: A newer apply overrides a waiting retry (B1)

    @Test("A manual pick drops a Focus's waiting retry at once, so the next readable settle doesn't put the Focus's profile back")
    func manualPickDropsAWaitingFocusRetry() async throws {
        try await run(seeding: ["P0", "F", "M"]) { h in
            h.manager.activeProfileID = h.id("P0")
            try arrange(h, "F")
            let captures = FixtureState(0)
            var input = ProfileApplication.TestInput.unreadableBar(in: h.directory)
            input.beforeBackup = { captures.value += 1 }
            await ProfileApplication.$testInput.withValue(input) {
                await h.focusStarts("F")
            }
            try #require(captures.value == 1)
            try #require(h.manager.applyCoordinator.notice?.message.contains("It will try again") == true)
            try await h.switchTo("M")
            #expect(h.manager.activeProfileID == h.id("M"))
            #expect(!h.manager.applyCoordinator.retryAtReadableSettle(), "M's admission dropped F's retry")
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("M") && captures.value == 1, "F isn't tried again")
        }
    }

    @Test("A manual pick answers a trigger's waiting retry once, superseded, when it's admitted, and sends nothing tagged for it")
    func manualPickAnswersAWaitingTriggerRetry() async throws {
        try await run(seeding: ["P0", "T", "M"]) { h in
            h.manager.activeProfileID = h.id("P0")
            try arrange(h, "T")
            let profile = try h.manager.loadProfile(id: h.id("T"))
            let events = FixtureState<[ModuleHostEvent]>([])
            let deliver = ProfileSwitchAnnouncer.deliverEvent
            defer { ProfileSwitchAnnouncer.deliverEvent = deliver }
            ProfileSwitchAnnouncer.deliverEvent = { _, event in events.value.append(event) }
            let replies = FixtureState<[ProfileApplyResult]>([])
            let key = ProfileApplyEpisode.Key(profileID: profile.id, source: .trigger, conditionGeneration: UUID())
            let options = ProfileApplication.Options(origin: .automatic(key), onReadableRetryCompletion: { replies.value.append($0) })
            let first = await ProfileApplication.$testInput.withValue(.unreadableBar(in: h.directory)) {
                await ProfileApplication(manager: h.manager, appState: h.appState).start(profile, options: options).value
            }
            try #require(first.retryPending && h.manager.applyCoordinator.pendingRetry(for: key) != nil)
            try await h.switchTo("M")
            try #require(replies.value.count == 1, "answered when M was admitted, before any settle")
            #expect(replies.value[0].layout == .superseded && replies.value[0].attemptID == first.attemptID)
            #expect(h.manager.applyCoordinator.pendingRetry(for: key) == nil)
            #expect(!h.manager.applyCoordinator.retryAtReadableSettle())
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("M") && replies.value.count == 1)
            // Triggers keeps that you overrode its trigger: no commit tagged with its request ever confirms it.
            #expect(Self.triggerTags(in: events.value).isEmpty)
            #expect(Self.origins(in: events.value) == [.profileApply(requestID: nil)], "M's own commit, untagged")
        }
    }

    @Test("Another profile's apply overrides a waiting settle or spacing retry of the profile before it", arguments: [
        ProfileApplyEpisode.Source.settle, .spacing,
    ])
    func anotherProfilesApplyOverridesAReapplyRetry(_ source: ProfileApplyEpisode.Source) async throws {
        try await run(seeding: ["P", "Q"]) { h in
            h.manager.activeProfileID = h.id("P")
            try arrange(h, "P")
            let captures = FixtureState(0)
            var input = ProfileApplication.TestInput.unreadableBar(in: h.directory)
            input.beforeBackup = { captures.value += 1 }
            await ProfileApplication.$testInput.withValue(input) {
                h.manager.reapplyActiveProfile(source: source)
                await h.settle()
            }
            try #require(captures.value == 1)
            let key = h.manager.applyCoordinator.episodes.key(for: h.id("P"), source: source, condition: source.rawValue)
            try #require(h.manager.applyCoordinator.pendingRetry(for: key) != nil, "P's reapply waits for a readable settle")
            // Q's Space, applied automatically: settings only, so it applies though the bar can't be read.
            h.manager.setAssociatedSpace(key: "space-B", forProfileID: h.id("Q"))
            h.spaceKey = "space-B"
            await h.manager.checkSpaceAndAutoSwitch()
            await h.settle()
            try #require(h.manager.activeProfileID == h.id("Q"))
            #expect(!h.manager.applyCoordinator.retryAtReadableSettle(), "Q's admission overrides P's \(source) retry")
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("Q") && captures.value == 1, "P isn't applied again in Q's Space")
            #expect(h.manager.applyCoordinator.pendingRetry(for: key) == nil)
        }
    }

    @Test("A Focus's waiting retry still runs after another profile's automatic Space apply, since the Focus still holds")
    func focusRetryOutlivesAnotherProfilesSpaceApply() async throws {
        try await run(seeding: ["P0", "F", "S"]) { h in
            h.manager.activeProfileID = h.id("P0")
            try arrange(h, "F")
            let captures = FixtureState(0)
            var input = ProfileApplication.TestInput.unreadableBar(in: h.directory)
            input.beforeBackup = { captures.value += 1 }
            let space = try #require(h.manager.profiles.first { $0.id == h.id("S") })
            await ProfileApplication.$testInput.withValue(input) {
                await h.focusStarts("F")
                #expect(captures.value == 1)
                // The production Space switch, as applyProfileForSpace makes it.
                h.manager.switchAutomatically(to: space, on: h.appState, trigger: "space-B", source: .space)
                await h.settle()
                #expect(h.manager.activeProfileID == h.id("S"))
                #expect(h.manager.applyCoordinator.retryAtReadableSettle(), "the Focus still holds, so its retry starts")
                await h.settle()
            }
            #expect(captures.value == 2, "the Focus's retry took its backup again")
        }
    }

    // MARK: Only a known hidden bar refuses in the lane (B2)

    @Test("In the lane the readability check takes the answer that asks no app; outside it, the one that may ask")
    func laneTakesTheAnswerThatAsksNoApp() {
        HiddenBarGate.$barDrawn.withValue({ true }) {
            HiddenBarGate.$barDrawnWithoutAsking.withValue({ false }) {
                #expect(ProfileApplication.barIsUnreadable(inLane: true, readability: .readable))
                #expect(!ProfileApplication.barIsUnreadable(inLane: false, readability: .readable))
            }
            HiddenBarGate.$barDrawnWithoutAsking.withValue({ nil }) {
                #expect(!ProfileApplication.barIsUnreadable(inLane: true, readability: .readable), "unknown goes ahead")
            }
        }
    }

    // MARK: A dropped retry takes back its promise (N3)

    @Test("A retry dropped when its condition ends takes the promise to try again out of its notice")
    func conditionEndTakesBackThePromise() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let key = setup.manager.applyCoordinator.episodes.key(for: setup.profile.id, source: .display, condition: "test-display")
        let first = await ProfileApplication.$testInput.withValue(.unreadableBar(in: setup.backups)) {
            await setup.apply(origin: .automatic(key))
        }
        try #require(first.retryPending)
        try #require(setup.manager.applyCoordinator.notice?.message.contains("It will try again") == true)
        setup.manager.applyCoordinator.endCondition(.display)
        let message = try #require(setup.manager.applyCoordinator.notice?.message)
        #expect(!message.contains("It will try again"))
        #expect(message.contains("Try again when the menu bar is showing."))
        #expect(setup.manager.applyCoordinator.notice?.attemptID == first.attemptID, "the same notice, revised")
        await setup.manager.applyCoordinator.dismissNotice(for: first.attemptID)
    }

    // MARK: A retry announces its switch once (N6)

    @Test("A retry after a refusal in the lane applies the settings again without announcing the switch again")
    func inLaneRetryAnnouncesOnce() async throws {
        let (world, manager, folder, profile) = try laneFixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = manager.applyCoordinator.episodes.key(for: profile.id, source: .display, condition: "test-display")
        let phases = FixtureState<[ProfileSwitch.Phase]>([])
        let applied = FixtureState(0)
        let first = await ProfileSwitchAnnouncer.$observePhase.withValue({ phases.value.append($0) }) {
            await ProfileApplication.$testInput.withValue(laneInput(folder)) {
                await withSpacing {
                    await manager.applyProfile(profile, to: world.appState, origin: .automatic(key)).value
                }
            }
        }
        try #require(first.layout == .refused(.barUnreadableInLane) && first.settings.wereApplied && first.retryPending)
        #expect(first.notice?.contains("It will try again when the menu bar is showing.") == true)
        #expect(phases.value == [.willApply])
        let retried: ProfileApplyResult? = await ProfileSwitchAnnouncer.$observePhase.withValue({ phases.value.append($0) }) {
            await ProfileApplication.$testInput.withValue(.admitting(backupsIn: folder)) {
                await withSpacing { () async -> ProfileApplyResult? in
                    guard manager.applyCoordinator.retryAtReadableSettle(), let task = manager.layoutTask else { return nil }
                    applied.value += 1
                    return await task.value
                }
            }
        }
        try #require(applied.value == 1, "the retry started")
        let result = try #require(retried)
        #expect(result.settings.wereApplied, "its settings are applied again")
        #expect(phases.value.filter { $0 == .willApply }.count == 1, "Scripts' will-apply hooks run once for the condition")
        if let notice = manager.applyCoordinator.notice { await manager.applyCoordinator.dismissNotice(for: notice.attemptID) }
    }

    // MARK: What Triggers is told of a mixed apply (B-2, N2)

    @Test("A mixed apply tells Triggers no profile is fully active, untagged, naming the profile it tried")
    func mixedApplyNamesTheProfileItTried() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let events = FixtureState<[ModuleHostEvent]>([])
        let deliver = ProfileSwitchAnnouncer.deliverEvent
        defer { ProfileSwitchAnnouncer.deliverEvent = deliver }
        ProfileSwitchAnnouncer.deliverEvent = { _, event in events.value.append(event) }
        let result = await ProfileApplication.$testInput.withValue(.admitting(backupsIn: setup.backups, verdict: .unverified(limits: []))) {
            await setup.apply(origin: .manual(.profilesPage))
        }
        #expect(result.settings.wereApplied && !result.fullyApplied)
        #expect(Self.origins(in: events.value) == [.clearedMixed(requestID: nil, attemptedProfileID: setup.profile.id)])
        await setup.manager.applyCoordinator.dismissNotice(for: result.attemptID)
    }

    @Test("A trigger restore arriving during the manual choice’s backup cannot cancel that choice")
    func restoreDuringManualPreflight() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let work = UUID()
        let owner = try #require(TriggerProfileOwner(
            previous: nil, activeID: work, token: UUID(), origin: .profileApply(requestID: UUID().uuidString)
        ))
        let coordinator = setup.manager.applyCoordinator
        let restore = Profile(name: "Home", content: setup.profile.content)
        let key = ProfileApplyEpisode.Key(profileID: restore.id, source: .trigger, conditionGeneration: UUID())
        var input = ProfileApplication.TestInput.admitting(backupsIn: setup.backups)
        let answers = FixtureState<[ProfileApplyResult]>([])
        input.beforeBackup = {
            #expect(!coordinator.allowsRestore(owner))
            let options = ProfileApplication.Options(origin: .automatic(key), admission: .init(restoreOwner: owner))
            let attempt = ProfileApplication(manager: setup.manager, appState: setup.world.appState)
            let result = await ProfileApplication.$testInput.withValue(nil) {
                await attempt.start(restore, options: options).value
            }
            answers.value.append(result)
        }
        let manual = await ProfileApplication.$testInput.withValue(input) {
            await setup.apply(origin: .manual(.profilesPage))
        }
        #expect(answers.value.count == 1)
        #expect(answers.value.first?.layout == .superseded)
        #expect(manual.fullyApplied && setup.manager.activeProfileID == setup.profile.id)
    }

    @Test("Spacing and settle name a maintenance reapply, even if only its settings took effect",
          arguments: [ProfileApplyEpisode.Source.spacing, .settle], [true, false])
    func maintenanceOrigin(_ source: ProfileApplyEpisode.Source, complete: Bool) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let events = FixtureState<[ModuleHostEvent]>([])
        let deliver = ProfileSwitchAnnouncer.deliverEvent
        defer { ProfileSwitchAnnouncer.deliverEvent = deliver }
        ProfileSwitchAnnouncer.deliverEvent = { _, event in events.value.append(event) }
        let key = ProfileApplyEpisode.Key(profileID: setup.profile.id, source: source, conditionGeneration: UUID())
        setup.manager.activeProfileID = setup.profile.id
        let verdict: ProfileApplyResult.LayoutVerdict = complete ? .applied(limits: []) : .unverified(limits: [])
        let result = await ProfileApplication.$testInput.withValue(.admitting(backupsIn: setup.backups, verdict: verdict)) {
            await setup.apply(origin: .automatic(key))
        }
        #expect(result.fullyApplied == complete)
        #expect(result.settings.wereApplied)
        #expect(Self.origins(in: events.value) == [.maintenance(attemptedProfileID: setup.profile.id)])
        if !complete { await setup.manager.applyCoordinator.dismissNotice(for: result.attemptID) }
    }

    @Test("Changing the selection without applying it also tells Triggers")
    func selectionWithoutApply() throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let id = setup.profile.id
        let events = FixtureState<[ModuleHostEvent]>([])
        let deliver = ProfileSwitchAnnouncer.deliverEvent
        defer { ProfileSwitchAnnouncer.deliverEvent = deliver }
        ProfileSwitchAnnouncer.deliverEvent = { _, event in events.value.append(event) }
        setup.manager.selectWithoutApplying(id, origin: .create)
        setup.manager.selectWithoutApplying(nil, origin: .delete(deletedID: id))
        setup.manager.selectWithoutApplying(id, origin: .undoRestore)
        #expect(Self.origins(in: events.value) == [.create, .delete(deletedID: id), .undoRestore])
    }

    @Test("A trigger's apply with no request ID on record is still tagged, with its condition, so Triggers never takes it for yours")
    func triggerCommitIsAlwaysTagged() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let events = FixtureState<[ModuleHostEvent]>([])
        let deliver = ProfileSwitchAnnouncer.deliverEvent
        defer { ProfileSwitchAnnouncer.deliverEvent = deliver }
        ProfileSwitchAnnouncer.deliverEvent = { _, event in events.value.append(event) }
        let key = ProfileApplyEpisode.Key(profileID: setup.profile.id, source: .trigger, conditionGeneration: UUID())
        let result = await ProfileApplication.$testInput.withValue(.admitting(backupsIn: setup.backups)) {
            await setup.apply(origin: .automatic(key))
        }
        #expect(result.fullyApplied)
        #expect(Self.origins(in: events.value) == [.profileApply(requestID: key.conditionGeneration.uuidString)])
    }

    // MARK: The event channel's "Triggers gone" wiring (Q5)

    @Test("The app's event channel drops its own waiting trigger retry, without a reply, when Triggers disconnects")
    func channelDropsTheTriggerRetryWhenTriggersGoes() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let appState = setup.world.appState
        let saved = ProfileSwitchAnnouncer.installEventServerForTesting(nil, host: nil)
        let savedHost = appState.moduleHost
        defer {
            ProfileSwitchAnnouncer.restoreEventServerForTesting(saved)
            appState.moduleHost = savedHost
        }
        ProfileSwitchAnnouncer.triggersGone = nil
        let started = FixtureState(0)
        let system = ModuleHostTests.FakeSystem()
        var environment = system.environment()
        environment.startEventServer = { started.value += 1 }
        environment.setScriptsEnabled = { _ in }
        let host = ModuleHost(environment: environment)
        host.remote = { nil }
        appState.moduleHost = host
        appState.startModuleEventChannel()
        try #require(started.value == 1)

        // A trigger's retry on the app's own profile manager, whose coordinator the channel's hook drops it from.
        let manager = appState.profileManager
        let replies = FixtureState<[ProfileApplyResult]>([])
        let key = ProfileApplyEpisode.Key(profileID: setup.profile.id, source: .trigger, conditionGeneration: UUID())
        let options = ProfileApplication.Options(origin: .automatic(key), onReadableRetryCompletion: { replies.value.append($0) })
        let first = await ProfileApplication.$testInput.withValue(.unreadableBar(in: setup.backups)) {
            await ProfileApplication(manager: manager, appState: appState).start(setup.profile, options: options).value
        }
        try #require(first.retryPending && manager.applyCoordinator.pendingRetry(for: key) != nil)
        ProfileSwitchAnnouncer.peerDidDisconnect(.triggers)
        #expect(manager.applyCoordinator.pendingRetry(for: key) == nil, "the channel's hook dropped it")
        #expect(replies.value.isEmpty, "a reply would open the module's URL")
        #expect(!manager.applyCoordinator.retryAtReadableSettle())
        await manager.applyCoordinator.dismissNotice(for: first.attemptID)
    }

    // MARK: Support

    /// The active-profile origins sent to Triggers, in order.
    private static func origins(in events: [ModuleHostEvent]) -> [ActiveProfileOrigin] {
        events.compactMap { event in
            if case let .activeProfileChanged(_, _, _, _, _, origin) = event { origin } else { nil }
        }
    }

    /// The trigger request IDs the commits sent to Triggers were tagged with.
    private static func triggerTags(in events: [ModuleHostEvent]) -> [String] {
        origins(in: events).compactMap { origin in
            switch origin {
            case let .profileApply(requestID?), let .clearedMixed(requestID?, _): requestID
            default: nil
            }
        }
    }

    private func withSpacing<T>(_ body: () async -> T) async -> T {
        await ProfileManager.$spacingApplyForTesting.withValue({ .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: []) }) {
            await body()
        }
    }
}
