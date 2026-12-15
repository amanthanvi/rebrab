//
//  ProfileLayoutVerdictTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
@Suite("Profile layout verdict", .scratchDefaults, .barReadable)
struct ProfileLayoutVerdictTests {
    @Test("A refused layout after admission sends neither a did-apply hook nor a success HUD")
    func refusedLayoutDoesNotReportSuccess() async throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        manager.place = { ("test-space", "test-display") }
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.target:Target"]]

        let previous = ProfileSwitchConfirmation.announce
        let previousHUD = ProfileSwitchConfirmation.present
        let previousSettings = ProfileSwitchConfirmation.isSettingsInFront
        defer {
            ProfileSwitchConfirmation.announce = previous
            ProfileSwitchConfirmation.present = previousHUD
            ProfileSwitchConfirmation.isSettingsInFront = previousSettings
        }
        var hooks: [ProfileSwitch] = []
        var confirmations: [String] = []
        ProfileSwitchConfirmation.announce = { hooks.append($0) }
        ProfileSwitchConfirmation.present = { confirmations.append($0) }
        ProfileSwitchConfirmation.isSettingsInFront = { false }

        let input = ProfileApplication.TestInput(preflight: { nil }, backupFolder: folder)
        let result = await ProfileApplication.$testInput.withValue(input) {
            await ProfileManager.$spacingApplyForTesting.withValue({ .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: []) }) {
                await manager.applyProfile(profile, to: world.appState, origin: .manual(.profilesPage)).value
            }
        }
        #expect(result.settings.wereApplied && result.layout == .refused(.layoutRefused))
        #expect(manager.activeProfileID == nil)
        #expect(hooks.isEmpty)
        #expect(confirmations.isEmpty)
        await manager.applyCoordinator.dismissNotice(for: result.attemptID)
    }

    @Test("An arrangement without a restorable backup refuses before changing settings or the active ID", arguments: [false, true])
    func noBackupPrecedesEffects(transient: Bool) async throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        manager.place = { ("test-space", "test-display") }
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.target:Target"]]
        profile.generalSettings.showOnHover.toggle()
        let previousProfile = UUID()
        manager.activeProfileID = previousProfile
        let settings = world.appState.settings.visibility.showOnHover

        let input = try transient ? .unreadableBar(in: folder) : ProfileApplication.TestInput.failingBackup(in: folder)
        let result = await ProfileApplication.$testInput.withValue(input) {
            await manager.applyProfile(profile, to: world.appState, origin: .manual(.profilesPage)).value
        }
        #expect(result.layout == .refused(transient ? .barUnreadableBeforeBackup : .backupUnavailable))
        #expect(result.settings == .untouched && result.backupURL == nil)
        #expect(manager.activeProfileID == previousProfile)
        #expect(world.appState.settings.visibility.showOnHover == settings)
        #expect(result.notice == "Rebrab couldn't save a backup of the current arrangement, so it didn't apply the profile. Try again when the menu bar is showing.")
    }

    @Test("Grant, controller and stand-down refusals produce no hooks, success HUD or restore backup", arguments: [
        ProfileApplyResult.Refusal.missingGrant, .controllerUnavailable, .stoodDown,
    ])
    func earlyRefusalsStayOutsideEffects(reason: ProfileApplyResult.Refusal) async throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.target:Target"]]
        let previous = UUID()
        manager.activeProfileID = previous
        let present = ProfileSwitchConfirmation.present
        defer { ProfileSwitchConfirmation.present = present }
        var hooks: [ProfileSwitch.Phase] = []
        var confirmations: [String] = []
        ProfileSwitchConfirmation.present = { confirmations.append($0) }
        let input = ProfileApplication.TestInput(preflight: { reason }, backupFolder: folder, beforeBackup: {
            Issue.record("A refused attempt must not capture the bar")
        })
        let result = await ProfileSwitchAnnouncer.$observePhase.withValue({ hooks.append($0) }) {
            await ProfileApplication.$testInput.withValue(input) {
                await manager.applyProfile(profile, to: world.appState, origin: .manual(.profilesPage)).value
            }
        }
        #expect(result.settings == .untouched && result.layout == .refused(reason) && result.backupURL == nil)
        #expect(hooks.isEmpty && confirmations.isEmpty && manager.activeProfileID == previous)
    }

    @Test("Access and readability are checked again after the backup returns", arguments: [true, false])
    func backupAwaitDoesNotCarryStaleAdmission(lostGrant: Bool) async throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        manager.place = { ("test-space", "test-display") }
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.target:Target"]]
        profile.generalSettings.showOnHover.toggle()
        let previousProfile = UUID()
        manager.activeProfileID = previousProfile
        let settings = world.appState.settings.visibility.showOnHover
        let refusal: ProfileApplyResult.Refusal = lostGrant ? .accessibilityUnavailable : .barUnreadableBeforeBackup
        var postBackup = false
        let input = ProfileApplication.TestInput(preflight: { postBackup ? refusal : nil }, backupFolder: folder, beforeBackup: {
            postBackup = true
        })
        let result = await ProfileApplication.$testInput.withValue(input) {
            await manager.applyProfile(profile, to: world.appState, origin: .manual(.profilesPage)).value
        }
        #expect(result.layout == .refused(refusal) && result.settings == .untouched)
        #expect(manager.activeProfileID == previousProfile && world.appState.settings.visibility.showOnHover == settings)
    }

    @Test("A bar lost at lane admission produces a layout refusal while keeping the accepted settings")
    func unreadableInLaneIsARefusal() async throws {
        let world = LayoutEditorWorld()
        let appState = world.appState
        appState.itemManager.appState = appState
        appState.menuBarManager.sectionController = RecordingSectionController(order: [:])
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        let id = try manager.saveProfile(name: "Work", from: appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.pin"]
        var checks = 0
        let input = ProfileApplication.TestInput(preflight: {
            checks += 1
            return checks == 3 ? .barUnreadableInLane : nil
        }, backupFolder: folder)
        let result = await ProfileApplication.$testInput.withValue(input) {
            await ProfileManager.$spacingApplyForTesting.withValue({ .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: []) }) {
                await manager.applyProfile(profile, to: appState, origin: .manual(.profilesPage)).value
            }
        }
        #expect(result.layout == .refused(.barUnreadableInLane) && result.settings.wereApplied)
        #expect(appState.itemManager.pinnedHiddenBundleIDs.isEmpty && manager.activeProfileID == nil)
        await manager.applyCoordinator.dismissNotice(for: result.attemptID)
    }

    @Test("A readable settle retries an automatic unreadable refusal once, and turning Profiles off cancels it", arguments: [true, false])
    func readableSettleRetryObeysProfilesFeature(retries: Bool) async throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        manager.place = { ("test-space", "test-display") }
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.target:Target"]]
        let key = manager.applyCoordinator.episodes.key(for: id, source: .display, condition: "test-display")
        var captures = 0
        var input = ProfileApplication.TestInput.unreadableBar(in: folder)
        input.beforeBackup = { captures += 1 }
        await ProfileApplication.$testInput.withValue(input) {
            let first = await manager.applyProfile(profile, to: world.appState, origin: .automatic(key)).value
            #expect(first.retryPending && first.settings == .untouched)
            Defaults.set(retries, forKey: .profilesEnabled)
            #expect(manager.applyCoordinator.retryAtReadableSettle() == retries)
            _ = await manager.layoutTask?.value
            #expect(!manager.applyCoordinator.retryAtReadableSettle())
        }
        #expect(captures == (retries ? 2 : 1))
    }

    @Test("A crowded bar's overflowed Visible owner is a limit, and the rest of the profile can verify")
    func overflowedVisibleOwnerCanBecomeActive() throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        let item = LayoutEditorWorld.item("Crowded")
        let owner = try #require(item.tag.namespace.bundleIdentifier)
        let fixture = ListingFixture(prefix: "ProfileOverflowVerdict")
        let controller = try fixture.controller(saved: ["visible": [item.uniqueIdentifier]])
        world.appState.menuBarManager.sectionController = controller
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = ["visible": [item.uniqueIdentifier]]
        let verifier = ProfileLayoutLiveVerification(appState: world.appState, profile: profile, expectedPlace: ("space", "display"))
        var limits = Set<ProfileApplyResult.Limit>()
        let expectedHiding = verifier.hidingExpected(
            from: [item.canonicalIdentifier: item], plan: HidingPlan(), controller: controller,
            overflowedOwners: [owner], limits: &limits
        )
        let expected = ProfileLayoutVerification.Expected(
            displayID: 1, sections: [item.canonicalIdentifier: "visible"], tableOrder: [], drawnOrder: [], hiddenOwners: expectedHiding, limits: limits
        )
        let sample = ProfileLayoutVerification.Sample(
            displayID: 1, steady: true, sections: expected.sections, positions: [:], drawnItems: [], hiddenOwners: [owner: true]
        )
        let verdict = ProfileLayoutVerification.verdict(for: expected, first: sample, afterSettle: sample)
        #expect(verdict == .applied(limits: [.macOSOverflow]))
        #expect(verdict.letsProfileBecomeActive)
        withExtendedLifetime(fixture) {}
    }

    @Test("The verifier carries concealment exclusions for reveal, app siblings, scope, presentation and overflow", arguments: [
        ProfileApplyResult.Limit.shownSection, .appSiblingsHideTogether, .testingWriteScope, .presentationOrRevealLock, .rebrabOverflow,
    ])
    func hidingLimitsAreScopedToTheItem(reason: ProfileApplyResult.Limit) throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        let item = LayoutEditorWorld.item("Kept")
        let owner = try #require(item.tag.namespace.bundleIdentifier)
        let section: MenuBarSectionName = reason == .rebrabOverflow ? .visible : .hidden
        let order = [section.rawValue: [item.uniqueIdentifier]]
        let fixture = ListingFixture(prefix: "ProfileHidingLimits")
        let controller = try fixture.controller(saved: order)
        world.appState.menuBarManager.sectionController = controller
        let id = try manager.saveProfile(name: "Work", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout.itemOrder = order
        let verifier = ProfileLayoutLiveVerification(appState: world.appState, profile: profile, expectedPlace: ("space", "display"))
        var plan = HidingPlan()
        switch reason {
        case .shownSection: controller.revealedSubject.send(.hidden)
        case .appSiblingsHideTogether: plan.splitApps.insert(owner)
        case .presentationOrRevealLock: controller.presenting.insert(item.canonicalIdentifier)
        case .rebrabOverflow: controller.setOverflowHiddenIdentifiers([item.canonicalIdentifier])
        default: break
        }
        var limits = Set<ProfileApplyResult.Limit>()
        let hiding = TestingWriteScope.$locations.withValue(reason == .testingWriteScope ? ["com.example.allowed"] : nil) {
            verifier.hidingExpected(
                from: [item.canonicalIdentifier: item], plan: plan, controller: controller, overflowedOwners: [], limits: &limits
            )
        }
        #expect(hiding.isEmpty && limits == [reason])
        withExtendedLifetime(fixture) {}
    }

    @Test("A slow reader returns no proof within the bounded read")
    func verifierDoesNotAwaitASlowReader() async {
        let start = ContinuousClock.now
        let result = await ProfileLayoutLiveVerification.boundedRead({
            try? await Task.sleep(for: .seconds(1))
            return (nil, nil)
        }, timeout: .milliseconds(10))
        #expect(result == nil)
        #expect(start.duration(to: .now) < .milliseconds(500))
    }
}
