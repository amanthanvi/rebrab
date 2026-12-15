//
//  ProfileApplyReviewFixTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit

/// The second review round of PRF-019 Stage 1 (#413): macOS's overflow in both directions, the verifier's read that asks
/// no app, the trusted profile episode, and the automatic reapplies and settles that must not replay a profile.
@MainActor
@Suite("Profile apply: review fixes", .serialized, .scratchDefaults, .barReadable)
struct ProfileApplyReviewFixTests {
    typealias Harness = ProfileManagerFocusRestoreTests.Harness

    // MARK: macOS's overflow

    @Test("A Hidden owner macOS shows only in its overflow is a limit, not a proved hide")
    func overflowedHiddenOwnerIsALimit() throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        let item = LayoutEditorWorld.item("Crowded")
        let owner = try #require(item.tag.namespace.bundleIdentifier)
        let order = [MenuBarSectionName.hidden.rawValue: [item.uniqueIdentifier]]
        let fixture = ListingFixture(prefix: "ProfileOverflowHidden")
        let controller = try fixture.controller(saved: order)
        world.appState.menuBarManager.sectionController = controller
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = order
        let verifier = ProfileLayoutLiveVerification(appState: world.appState, profile: profile, expectedPlace: ("space", "display"))
        var limits = Set<ProfileApplyResult.Limit>()
        let hiding = verifier.hidingExpected(
            from: [item.canonicalIdentifier: item], plan: HidingPlan(), controller: controller, overflowedOwners: [owner], limits: &limits
        )
        #expect(hiding.isEmpty)
        #expect(limits == [.macOSOverflow])
        withExtendedLifetime(fixture) {}
    }

    @Test("Only an owner with no item painted outside the overflow counts as overflowed")
    func overflowedOwnersHaveNothingPainted() {
        let bar = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 900, y: 0, width: 30, height: 33), ownerPID: 21, bundleID: "com.example.only", childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 950, y: 0, width: 30, height: 33), ownerPID: 22, bundleID: "com.example.split", childIndex: 1),
            DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 995, y: 1, width: 18, height: 30), ownerPID: 1,
                      identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 2),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1200, y: 0, width: 30, height: 33), ownerPID: 22, bundleID: "com.example.split", childIndex: 3),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1548, y: 0, width: 160, height: 33), ownerPID: 1,
                      identifier: "com.apple.menuextra.clock", childIndex: 4),
        ])
        let resolved = ItemResolver.resolve(bar, table: PositionTable(raw: [:]))
        #expect(ProfileLayoutLiveVerification.overflowedOwners(in: resolved) == ["com.example.only"])
    }

    // MARK: The verifier asks no app

    @Test("The no-ask read gives a fresh cached full-screen answer, or nil, and never asks the app")
    func cachedAnswerNeverReads() {
        var elapsed: Duration = .zero
        let start = ContinuousClock.now
        let cache = FullScreenSpaceCache(now: { start + elapsed })
        let key = FullScreenSpaceCache.Key(displayID: 1, pid: 20, bounds: CGRect(x: 0, y: 33, width: 1728, height: 1084))
        #expect(cache.cachedAnswer(for: key) == nil)
        #expect(cache.reads == 0, "nothing cached, and still nothing asked")
        #expect(cache.answer(for: key) { true })
        #expect(cache.cachedAnswer(for: key) == true)
        elapsed = .seconds(1)
        #expect(cache.cachedAnswer(for: key) == nil, "a stale answer is unknown")
        #expect(cache.reads == 1)
    }

    // MARK: The trusted profile episode

    @Test("A profile episode counts only from Rebrab's own Triggers module that passes the signature check")
    func untrustedEpisodeIsDropped() throws {
        let episode = UUID()
        let host = try #require(Bundle.main.bundleIdentifier)
        let module = { (name: String) in
            SettingsURISender(bundleIdentifier: host + ModuleLaunchEnvironment.moduleBundleSeparator + name, teamIdentifier: "TEAM", codeHash: nil)
        }
        let triggers = module(ModuleIdentifier.triggers.rawValue)
        let trusted: (SettingsURISender?) -> Bool = { _ in true }
        #expect(SettingsURIHandler.trustedProfileEpisode(episode, sender: triggers, builtInTrust: trusted) == episode)
        #expect(SettingsURIHandler.trustedProfileEpisode(episode, sender: triggers, builtInTrust: { _ in false }) == nil)
        #expect(SettingsURIHandler.trustedProfileEpisode(episode, sender: module(ModuleIdentifier.widgets.rawValue), builtInTrust: trusted) == nil)
        let outsider = SettingsURISender(bundleIdentifier: "com.example.launcher", teamIdentifier: "TEAM", codeHash: nil)
        #expect(SettingsURIHandler.trustedProfileEpisode(episode, sender: outsider, builtInTrust: trusted) == nil)
        #expect(SettingsURIHandler.trustedProfileEpisode(episode, sender: nil, builtInTrust: trusted) == nil)
        #expect(SettingsURIHandler.trustedProfileEpisode(episode, sender: triggers) == nil, "a team that isn't this build's isn't trusted")
    }

    // MARK: Nothing replays a profile

    @Test("A Focus apply that partly failed isn't replayed by a readable settle or by the Focus signalling again")
    func partlyFailedFocusIsNotReplayed() async throws {
        try await run(seeding: ["A", "B"]) { h in
            h.manager.activeProfileID = h.id("A")
            try arrange(h, "B")
            let backups = Count()
            let input = ProfileApplication.TestInput(preflight: { nil }, backupFolder: h.directory, beforeBackup: {
                backups.value += 1
            }, verify: { .failed(.arrangementMismatch, limits: []) })
            await ProfileApplication.$testInput.withValue(input) {
                await h.focusStarts("B")
                #expect(backups.value == 1)
                #expect(h.manager.activeProfileID == nil, "a mixed result leaves no profile active")
                #expect(!h.manager.applyCoordinator.retryAtReadableSettle(), "only an unreadable-bar refusal waits for a settle")
                #expect(ProfileSettleReapply.step(
                    activeProfileID: h.manager.activeProfileID,
                    lastSettledProfileID: ProfileSettleReapply.Record().lastSettledProfileID,
                    pendingApplyProfileID: h.manager.pendingApplyProfileID
                ) == .keep)
                await h.focusStarts("B")
            }
            #expect(backups.value == 1, "B ran once")
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("A"))
        }
    }

    @Test("A readable-settle retry dropped before it starts still answers its waiter, once (N1)")
    func droppedRetryAnswers() {
        let coordinator = ProfileApplyCoordinator()
        let key = ProfileApplyEpisode.Key(profileID: UUID(), source: .trigger, conditionGeneration: UUID())
        let request = ProfileApplyRequest(attemptID: UUID(), profileID: key.profileID, origin: .automatic(key))
        let answers = Count()
        coordinator.retryAfterNextReadableSettle(key, result: request.result(layout: .refused(.barUnreadableBeforeBackup))) {
            Issue.record("An episode that isn't waiting for a settle doesn't start its retry")
            return true
        } discard: {
            answers.value += 1
        }
        #expect(!coordinator.retryAtReadableSettle())
        #expect(answers.value == 1)
        #expect(!coordinator.retryAtReadableSettle())
        #expect(answers.value == 1)
    }

    @Test("A reapply while the same profile's apply is pending starts nothing; while another's is, it runs after it", arguments: [true, false])
    func reapplyWaitsForAnotherProfile(samePending: Bool) async throws {
        try await run(seeding: ["A", "B"]) { h in
            h.manager.activeProfileID = h.id("A")
            try arrange(h, "A")
            try arrange(h, "B")
            // A layout engine of sorts, so an arrangement apply can fully apply.
            h.appState.itemManager.appState = h.appState
            h.appState.menuBarManager.sectionController = RecordingSectionController(order: [:])
            let backups = Count()
            let (entered, enteredAnswer) = AsyncStream<Void>.makeStream()
            let (resume, resumeAnswer) = AsyncStream<Void>.makeStream()
            let input = ProfileApplication.TestInput(preflight: { nil }, backupFolder: h.directory, beforeBackup: {
                backups.value += 1
                if backups.value == 1 {
                    enteredAnswer.yield(())
                    for await _ in resume { break }
                }
            }, verify: { .applied(limits: []) })
            let applied = Count()
            let announce = ProfileSwitchConfirmation.announce
            defer { ProfileSwitchConfirmation.announce = announce }
            // Every fully applied apply announces, whether or not it needed a backup.
            ProfileSwitchConfirmation.announce = { _ in applied.value += 1 }
            try await ProfileApplication.$testInput.withValue(input) {
                if samePending {
                    h.manager.reapplyActiveProfile()
                } else {
                    _ = try h.manager.switchToProfile(id: h.id("B"), on: h.appState)
                }
                for await _ in entered { break }
                let pending = try #require(h.manager.layoutTask)
                h.manager.reapplyActiveProfile()
                #expect(h.manager.layoutTask == pending, "the pending apply isn't replaced")
                resumeAnswer.yield(())
                await h.settle()
                for _ in 0 ..< 100 where h.manager.layoutTask == nil && applied.value < 2 {
                    await Task.yield()
                }
                await h.settle()
            }
            enteredAnswer.finish()
            resumeAnswer.finish()
            #expect(applied.value == (samePending ? 1 : 2), "the pending apply, then a reapply only after another profile's")
        }
    }

    // MARK: Support

    @MainActor
    final class Count {
        var value = 0
    }

    /// Gives the profile an arrangement, so its apply takes a backup.
    private func arrange(_ h: Harness, _ name: String) throws {
        var profile = try h.manager.loadProfile(id: h.id(name))
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.work:Work"]]
        try h.manager.replaceProfile(profile)
    }

    /// Runs body with the HUD recorded and put back after, as the Focus restore suite does.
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
        if let notice = harness.manager.applyCoordinator.notice {
            await harness.manager.applyCoordinator.dismissNotice(for: notice.attemptID)
        }
    }
}
