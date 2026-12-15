//
//  ProfileApplyRoundTwoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// PRF-019 Stage 1 (#413), the second review round: episodes that end only by their own condition, an admitted apply
/// that runs to its real outcome, the in-lane readability check and the notice's promise.
@MainActor
@Suite("Profile apply: review round two", .serialized, .scratchDefaults, .barReadable)
struct ProfileApplyRoundTwoTests {
    typealias Harness = ProfileManagerFocusRestoreTests.Harness
    typealias Count = ProfileApplyReviewFixTests.Count

    // MARK: A retry keeps its own condition (A-B1)

    @Test("A Focus refused as unreadable still retries after the Space changes, since its condition is the Focus")
    func focusRetryOutlivesASpaceChange() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            h.manager.activeProfileID = h.id("P0")
            try arrange(h, "F")
            let captures = Count()
            var input = ProfileApplication.TestInput.unreadableBar(in: h.directory)
            input.beforeBackup = { captures.value += 1 }
            await ProfileApplication.$testInput.withValue(input) {
                await h.focusStarts("F")
                #expect(captures.value == 1)
                h.spaceKey = "space-B"
                #expect(h.manager.applyCoordinator.retryAtReadableSettle(), "the Focus still holds, so its retry starts")
                await h.settle()
            }
            #expect(captures.value == 2, "the retry took its backup again")
        }
    }

    @Test("Only a Space's or a display's own part of the place ends its retry")
    func onlyTheSourcesOwnPlaceCounts() {
        let start: (spaceKey: String?, displayUUID: String?) = ("space-A", "display-1")
        let swiped: (spaceKey: String?, displayUUID: String?) = ("space-B", "display-1")
        let docked: (spaceKey: String?, displayUUID: String?) = ("space-A", "display-2")
        #expect(!ProfileApplication.conditionHolds(.space, startingPlace: start, now: swiped))
        #expect(ProfileApplication.conditionHolds(.space, startingPlace: start, now: docked))
        #expect(!ProfileApplication.conditionHolds(.display, startingPlace: start, now: docked))
        #expect(ProfileApplication.conditionHolds(.display, startingPlace: start, now: swiped))
        for source in [ProfileApplyEpisode.Source.focus, .focusRestore, .trigger, .startup, .settle, .spacing] {
            #expect(ProfileApplication.conditionHolds(source, startingPlace: start, now: (nil, nil)))
        }
    }

    // MARK: Episodes that end (A-S1, A-S6)

    @Test("A settle reapplies the active profile each time it comes, not only the first")
    func settleReapplyRunsEachTime() async throws {
        try await run(seeding: ["P"]) { h in
            h.manager.activeProfileID = h.id("P")
            let announced = Count()
            let announce = ProfileSwitchConfirmation.announce
            defer { ProfileSwitchConfirmation.announce = announce }
            ProfileSwitchConfirmation.announce = { _ in announced.value += 1 }
            h.manager.reapplyActiveProfile(source: .settle)
            await h.settle()
            h.manager.reapplyActiveProfile(source: .settle)
            await h.settle()
            #expect(announced.value == 2)
        }
    }

    @Test("A Focus end that falls back to the binding applies it afresh, though the binding applied before the Focus")
    func focusEndBindingIsAFreshDecision() async throws {
        try await run(seeding: ["Desk", "M", "F"]) { h in
            h.manager.setAssociatedDisplay(uuid: "display-1", forProfileID: h.id("Desk"))
            await h.manager.applyProfileForSpaceOrDisplay()
            await h.settle()
            try #require(h.manager.activeProfileID == h.id("Desk"))
            try await h.switchTo("M")
            await h.focusStarts("F")
            // The profile to go back to is gone, so the end falls back to the display's binding (T10).
            try h.manager.deleteProfile(id: h.id("M"))
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("Desk"))
        }
    }

    // MARK: An admitted apply runs to its real outcome (A-S2)

    @Test("Swiping to an unbound Space while a Space apply is admitted reports its real outcome with a notice")
    func swipeMidApplyReportsItsOutcome() async throws {
        try await run(seeding: ["P0", "P"]) { h in
            h.manager.activeProfileID = h.id("P0")
            try arrange(h, "P")
            h.manager.setAssociatedSpace(key: "space-B", forProfileID: h.id("P"))
            h.appState.itemManager.appState = h.appState
            h.appState.menuBarManager.sectionController = RecordingSectionController(order: [:])
            let gate = ProfileGroupsLandingTests.WaveGate()
            let result = try await ProfileApplication.$testInput.withValue(.admitting(backupsIn: h.directory)) {
                try await ProfileManager.$spacingApplyForTesting.withValue({ await gate.run() }) {
                    h.spaceKey = "space-B"
                    await h.manager.checkSpaceAndAutoSwitch()
                    let task = try #require(h.manager.layoutTask)
                    for _ in 0 ..< 500 where gate.calls == 0 {
                        await Task.yield()
                    }
                    try #require(gate.calls == 1, "P's apply was admitted and is in its spacing wave")
                    h.spaceKey = "space-C"
                    await h.manager.checkSpaceAndAutoSwitch()
                    gate.open()
                    return await task.value
                }
            }
            #expect(result.layout == .interrupted && result.settings.wereApplied, "never a silent superseded")
            #expect(h.manager.applyCoordinator.notice?.attemptID == result.attemptID)
            #expect(h.manager.activeProfileID == nil)
        }
    }

    // MARK: Readability after the backup (item 5)

    @Test("The bar going out of sight while the backup is saved refuses the apply before its settings change")
    func barHiddenDuringTheBackupRefuses() async throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        manager.place = { ("test-space", "test-display") }
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.target:Target"]]
        profile.generalSettings.showOnHover.toggle()
        let previous = UUID()
        manager.activeProfileID = previous
        let settings = world.appState.settings.visibility.showOnHover
        let hidden = Count()
        // The checks before the backup pass; only the bar's own state changes while it is saved.
        let input = ProfileApplication.TestInput(preflight: { nil }, backupFolder: folder, beforeBackup: { hidden.value = 1 })
        let result = await HiddenBarGate.$barDrawn.withValue({ hidden.value == 0 }) {
            await ProfileApplication.$testInput.withValue(input) {
                await manager.applyProfile(profile, to: world.appState, origin: .manual(.profilesPage)).value
            }
        }
        #expect(result.layout == .refused(.barUnreadableBeforeBackup) && result.settings == .untouched)
        #expect(manager.activeProfileID == previous && world.appState.settings.visibility.showOnHover == settings)
        await manager.applyCoordinator.dismissNotice(for: result.attemptID)
    }

    // MARK: The in-lane readability check (ruling 13, B2)

    @Test("In the lane and outside it only a known hidden bar is unreadable; an unknown drawn-bar answer goes ahead (B2)")
    func onlyAKnownHiddenBarIsUnreadable() {
        HiddenBarGate.$barDrawn.withValue({ nil }) {
            #expect(!ProfileApplication.barIsUnreadable(inLane: true, readability: .readable), "a stale full-screen cache isn't a hidden bar")
            #expect(!ProfileApplication.barIsUnreadable(inLane: false, readability: .readable))
        }
        HiddenBarGate.$barDrawn.withValue({ true }) {
            #expect(!ProfileApplication.barIsUnreadable(inLane: true, readability: .readable))
        }
        HiddenBarGate.$barDrawn.withValue({ false }) {
            #expect(ProfileApplication.barIsUnreadable(inLane: true, readability: .readable))
            #expect(ProfileApplication.barIsUnreadable(inLane: false, readability: .readable))
        }
        #expect(ProfileApplication.barIsUnreadable(inLane: true, readability: .untrusted))
    }

    @Test("An automatic apply refused in the lane waits for one readable settle and says so")
    func automaticInLaneRefusalWaitsForASettle() async throws {
        let (world, manager, folder, profile) = try laneFixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = manager.applyCoordinator.episodes.key(for: profile.id, source: .display, condition: "test-display")
        let result = await ProfileApplication.$testInput.withValue(laneInput(folder)) {
            await ProfileManager.$spacingApplyForTesting.withValue({ .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: []) }) {
                await manager.applyProfile(profile, to: world.appState, origin: .automatic(key)).value
            }
        }
        #expect(result.layout == .refused(.barUnreadableInLane) && result.retryPending)
        #expect(result.notice?.contains("It will try again when the menu bar is showing.") == true)
        #expect(manager.applyCoordinator.pendingRetry(for: key) != nil)
        manager.applyCoordinator.discardReadableRetries()
        await manager.applyCoordinator.dismissNotice(for: result.attemptID)
    }

    @Test("A notice that promised a retry drops the promise when its episode ends before the retry is set")
    func endedEpisodeDropsThePromise() async throws {
        let (world, manager, folder, profile) = try laneFixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = manager.applyCoordinator.episodes.key(for: profile.id, source: .display, condition: "test-display")
        let deliver = ProfileSwitchAnnouncer.deliverEvent
        defer { ProfileSwitchAnnouncer.deliverEvent = deliver }
        // The committed event goes out after the notice's promise is decided and before the episode finishes.
        ProfileSwitchAnnouncer.deliverEvent = { _, event in
            if case .activeProfileChanged = event { manager.applyCoordinator.endCondition(.display) }
        }
        let result = await ProfileApplication.$testInput.withValue(laneInput(folder)) {
            await ProfileManager.$spacingApplyForTesting.withValue({ .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: []) }) {
                await manager.applyProfile(profile, to: world.appState, origin: .automatic(key)).value
            }
        }
        #expect(result.layout == .refused(.barUnreadableInLane) && !result.retryPending)
        let message = try #require(manager.applyCoordinator.notice?.message)
        #expect(!message.contains("It will try again"))
        #expect(message.contains("Try again when the menu bar is showing."))
        #expect(manager.applyCoordinator.pendingRetry(for: key) == nil)
        await manager.applyCoordinator.dismissNotice(for: result.attemptID)
    }

    @Test("Only a notice for a result that isn't fully applied keeps the backup; notch warnings alone don't")
    func onlyAMixedNoticeKeepsTheBackup() {
        let request = ProfileApplyRequest(attemptID: UUID(), profileID: UUID(), origin: .manual(.menu))
        let warned = request.result(settings: .applied(notchWarnings: ["Weather wasn't turned on."]), layout: .applied(limits: []))
        #expect(warned.notice != nil && !ProfileApplication.noticeKeepsBackup(warned))
        #expect(ProfileApplication.noticeKeepsBackup(request.result(settings: .applied(notchWarnings: []), layout: .unverified(limits: []))))
        #expect(!ProfileApplication.noticeKeepsBackup(request.result(settings: .applied(notchWarnings: []), layout: .applied(limits: []))))
    }

    // MARK: Support

    /// Gives the profile an arrangement, so its apply takes a backup.
    private func arrange(_ h: Harness, _ name: String) throws {
        var profile = try h.manager.loadProfile(id: h.id(name))
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.work:Work"]]
        try h.manager.replaceProfile(profile)
    }

    /// An app with a layout engine of sorts and a profile whose pins need the lane.
    private func laneFixture() throws -> (LayoutEditorWorld, ProfileManager, URL, Profile) {
        let world = LayoutEditorWorld()
        world.appState.itemManager.appState = world.appState
        world.appState.menuBarManager.sectionController = RecordingSectionController(order: [:])
        let folder = try ProfileTestDirectory.make(seeding: [])
        let manager = ProfileManager(profilesDirectory: folder)
        manager.place = { ("test-space", "test-display") }
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.pin"]
        return (world, manager, folder, profile)
    }

    /// Passes the checks before the backup and after it, and finds the bar unreadable in the lane.
    private func laneInput(_ folder: URL) -> ProfileApplication.TestInput {
        var checks = 0
        return ProfileApplication.TestInput(preflight: {
            checks += 1
            return checks == 3 ? .barUnreadableInLane : nil
        }, backupFolder: folder)
    }

    /// Runs body with the HUD recorded and put back after.
    private func run(seeding names: [String], _ body: (Harness) async throws -> Void) async throws {
        let harness = try Harness(seeding: names)
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        let present = ProfileSwitchConfirmation.present, inFront = ProfileSwitchConfirmation.isSettingsInFront
        defer {
            ProfileSwitchConfirmation.present = present
            ProfileSwitchConfirmation.isSettingsInFront = inFront
        }
        ProfileSwitchConfirmation.present = { harness.shown.append($0) }
        ProfileSwitchConfirmation.isSettingsInFront = { false }
        try await body(harness)
        harness.manager.applyCoordinator.discardReadableRetries()
        if let notice = harness.manager.applyCoordinator.notice {
            await harness.manager.applyCoordinator.dismissNotice(for: notice.attemptID)
        }
    }
}
