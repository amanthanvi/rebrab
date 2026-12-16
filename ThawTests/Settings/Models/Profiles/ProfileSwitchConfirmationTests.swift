//
//  ProfileSwitchConfirmationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit

/// A finished profile switch names its profile once, whatever started it, and nothing in the cases where the user
/// already sees it or didn't ask for it (PRF-022). Applies run against an AppState that was never set up, as in
/// ProfileManagerApplyTests, so no layout engine runs; the settings half still applies and the switch finishes.
@MainActor
@Suite("Profile switch confirmation", .serialized, .scratchDefaults)
struct ProfileSwitchConfirmationTests {
    /// An AppState whose spacing offset already matches the values on disk, so an apply writes no spacing.
    private static func makeAppState() throws -> AppState {
        let appState = AppState()
        let offset = (DisplaySettingsManager.currentSystemSpacing() ?? 16) - 16
        try #require(appState.spacingManager.isOnDisk(offset: offset), "spacing and padding on disk differ")
        appState.spacingManager.offset = offset
        appState.spacingManager.spacingApplyMode = .writeOnly
        return appState
    }

    /// Runs body with a manager over profiles of these names, recording the confirmations instead of showing them.
    /// settingsInFront answers the Settings check. Returns the profile names confirmed, in order.
    private func confirmations(
        seeding names: [String],
        launchRecord: ProfileLaunchApply.Record? = nil,
        settingsInFront: Bool = false,
        _ body: (ProfileManager, AppState) async throws -> Void
    ) async throws -> [String] {
        var shown: [String] = []
        let present = ProfileSwitchConfirmation.present
        let inFront = ProfileSwitchConfirmation.isSettingsInFront
        defer {
            ProfileSwitchConfirmation.present = present
            ProfileSwitchConfirmation.isSettingsInFront = inFront
        }
        ProfileSwitchConfirmation.present = { shown.append($0) }
        ProfileSwitchConfirmation.isSettingsInFront = { settingsInFront }

        let tmp = try ProfileTestDirectory.make(seeding: names)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let manager = ProfileManager(profilesDirectory: tmp, launchRecord: launchRecord)
        let appState = try Self.makeAppState()
        manager.appState = appState
        try await body(manager, appState)
        _ = await manager.layoutTask?.value
        return shown
    }

    private func id(_ name: String, in manager: ProfileManager) throws -> UUID {
        try #require(manager.profiles.first { $0.name == name }).id
    }

    @Test("The decision: asked for, on, and Settings not in front")
    func decision() {
        for requested in [false, true] {
            for isEnabled in [false, true] {
                for settingsInFront in [false, true] {
                    #expect(
                        ProfileSwitchConfirmation.confirms(requested: requested, isEnabled: isEnabled, settingsInFront: settingsInFront)
                            == (requested && isEnabled && !settingsInFront)
                    )
                }
            }
        }
    }

    @Test("It's on unless turned off")
    func onByDefault() {
        #expect(Defaults.DefaultValue.confirmProfileSwitches)
        #expect(Defaults.bool(forKey: .confirmProfileSwitches))
    }

    @Test("A stale trigger completion reports the switch without naming the profile on screen")
    func retiredTriggerDoesNotPresent() async throws {
        let announce = ProfileSwitchConfirmation.announce
        defer { ProfileSwitchConfirmation.announce = announce }
        var events: [String] = []
        ProfileSwitchConfirmation.announce = { events.append($0.profileName) }
        let shown = try await confirmations(seeding: []) { _, _ in
            let stale = ProfileSwitch(
                profileID: UUID(), profileName: "Private", previousProfileID: nil, previousProfileName: nil, triggerEpoch: UUID()
            )
            let manual = ProfileSwitch(profileID: UUID(), profileName: "Manual", previousProfileID: nil, previousProfileName: nil)
            ProfileSwitchConfirmation.switchFinished(stale, requested: true)
            ProfileSwitchConfirmation.switchFinished(manual, requested: true)
        }
        #expect(events == ["Private", "Manual"])
        #expect(shown == ["Manual"])
    }

    @Test("A refused profile layout produces neither a finished hook nor an applied HUD")
    func refusedLayoutDoesNotAnnounceSuccess() {
        let request = ProfileApplyRequest(attemptID: UUID(), profileID: UUID(), origin: .manual(.menu))
        let event = ProfileSwitch(profileID: request.profileID, profileName: "Work", previousProfileID: nil, previousProfileName: nil)
        var announced: [ProfileSwitch] = []
        var shown: [String] = []
        let announce = ProfileSwitchConfirmation.announce
        let present = ProfileSwitchConfirmation.present
        let inFront = ProfileSwitchConfirmation.isSettingsInFront
        defer {
            ProfileSwitchConfirmation.announce = announce
            ProfileSwitchConfirmation.present = present
            ProfileSwitchConfirmation.isSettingsInFront = inFront
        }
        ProfileSwitchConfirmation.announce = { announced.append($0) }
        ProfileSwitchConfirmation.present = { shown.append($0) }
        ProfileSwitchConfirmation.isSettingsInFront = { false }

        let refused = request.result(settings: .applied(notchWarnings: []), layout: .refused(.layoutRefused))
        ProfileSwitchConfirmation.complete(refused, event: event, requested: true, spacersKeptVisible: false)
        #expect(announced.isEmpty)
        #expect(shown.isEmpty)
    }

    @Test("A switch by ID, as a shortcut, the Rebrab menu, Rebrab Bar and the Swap bar make, names its profile once")
    func switchByID() async throws {
        let shown = try await confirmations(seeding: ["Work", "Home"]) { manager, appState in
            try manager.switchToProfile(id: id("Home", in: manager), on: appState, relaunchesApps: false)
        }
        #expect(shown == ["Home"])
    }

    @Test("An awaited apply, as the Shortcuts action, a rebrab:// link (so a trigger) and Search make, names its profile once")
    func awaitedApply() async throws {
        let shown = try await confirmations(seeding: ["Work", "Home"]) { manager, appState in
            try await manager.applyProfileAwaitingLayout(id: id("Work", in: manager), to: appState)
        }
        #expect(shown == ["Work"])
    }

    @Test("An automatic switch by display or Space names its profile")
    func automaticSwitch() async throws {
        let shown = try await confirmations(seeding: ["Desk"]) { manager, appState in
            let meta = try #require(manager.profiles.first)
            manager.switchAutomatically(to: meta, on: appState, trigger: "a test", relaunchesApps: false)
        }
        #expect(shown == ["Desk"])
    }

    @Test("A Focus filter's switch names its profile")
    func focusFilterSwitch() async throws {
        let shown = try await confirmations(seeding: ["Focus"]) { manager, _ in
            try await manager.applyFocusFilterProfile(requested: id("Focus", in: manager).uuidString)
        }
        #expect(shown == ["Focus"])
    }

    @Test("A switch made on the Profiles page shows nothing: the page marks the active profile")
    func profilesPageSwitch() async throws {
        let shown = try await confirmations(seeding: ["Work"]) { manager, appState in
            let performer = ProfilePagePerformer(profileManager: manager, appState: appState)
            let done = try performer.perform(.apply(id: id("Work", in: manager), spacingRelaunchApproved: false))
            _ = await done.applying?.value
        }
        #expect(shown.isEmpty)
    }

    @Test("Reapplying the active profile shows nothing")
    func reapply() async throws {
        let shown = try await confirmations(seeding: ["Work"]) { manager, _ in
            manager.activeProfileID = try id("Work", in: manager)
            manager.reapplyActiveProfile()
        }
        #expect(shown.isEmpty)
    }

    @Test("The launch's own apply shows nothing; a switch once the launch is over does")
    func launchApply() async throws {
        let shown = try await confirmations(seeding: ["Launch", "Later"], launchRecord: ProfileLaunchApply.Record()) { manager, appState in
            #expect(manager.launchGate.isLaunching)
            try manager.switchToProfile(id: id("Launch", in: manager), on: appState, relaunchesApps: false)
            // The launch closes before the launch apply's layout finishes; that apply still shows nothing.
            manager.launchGate.close()
            _ = await manager.layoutTask?.value
            try manager.switchToProfile(id: id("Later", in: manager), on: appState, relaunchesApps: false)
        }
        #expect(shown == ["Later"])
    }

    @Test("A switch that fails to load shows nothing, and one a newer switch overtakes shows nothing")
    func failedAndOvertaken() async throws {
        let shown = try await confirmations(seeding: ["First", "Second"]) { manager, appState in
            #expect(throws: (any Error).self) { try manager.switchToProfile(id: UUID(), on: appState, relaunchesApps: false) }
            try manager.switchToProfile(id: id("First", in: manager), on: appState, relaunchesApps: false)
            try manager.switchToProfile(id: id("Second", in: manager), on: appState, relaunchesApps: false)
        }
        #expect(shown == ["Second"])
    }

    @Test("With the setting off, no switch shows anything")
    func settingOff() async throws {
        Defaults.set(false, forKey: .confirmProfileSwitches)
        let shown = try await confirmations(seeding: ["Work", "Home"]) { manager, appState in
            try manager.switchToProfile(id: id("Home", in: manager), on: appState, relaunchesApps: false)
            _ = await manager.layoutTask?.value
            try await manager.applyProfileAwaitingLayout(id: id("Work", in: manager), to: appState)
        }
        #expect(shown.isEmpty)
    }

    @Test("With Settings in front, no switch shows anything")
    func settingsInFront() async throws {
        let shown = try await confirmations(seeding: ["Work"], settingsInFront: true) { manager, appState in
            try manager.switchToProfile(id: id("Work", in: manager), on: appState, relaunchesApps: false)
        }
        #expect(shown.isEmpty)
    }

    // The apply's own readiness check after its backup runs in tests too (PRF-019 item 5), so the bar can be read here.
    @Test("Shortcuts and launcher URLs name only the profile when placing a spacer or matching an old name", .barReadable, arguments: [false, true])
    func externalApplyRoutesShowOnlyTheProfileName(legacy: Bool) async throws {
        let tmp = try ProfileTestDirectory.make(seeding: ["Desk"])
        defer { try? FileManager.default.removeItem(at: tmp) }
        let appState = try ProfileManager.$directoryOverride.withValue(tmp) { try Self.makeAppState() }
        let manager = appState.profileManager
        let desk = try id("Desk", in: manager)
        let spacer = MenuBarSpacer()
        Defaults.set(try JSONEncoder().encode([spacer]), forKey: .menuBarSpacers)
        let oldPrefix = "com.stonerl.Thaw:\(MenuBarSpacerIdentity.legacyAutosavePrefix)"
        let alias = oldPrefix + spacer.id.uuidString
        let malformed = oldPrefix + "not-a-uuid"
        let asked = legacy ? [alias, malformed] : [spacer.identifier]
        let landed = legacy ? [spacer.identifier, malformed] : [spacer.identifier]
        let initial = legacy ? ["hidden": asked] : ["alwaysHidden": asked]
        let fixture = ListingFixture(prefix: "ExternalApplyConfirmation")
        let controller = try fixture.controller(saved: initial)
        appState.itemManager.appState = appState
        appState.menuBarManager.sectionController = controller
        var profile = try manager.loadProfile(id: desk)
        profile.menuBarLayout.itemOrder = ["hidden": asked]
        profile.menuBarLayout.imported = legacy
        try manager.replaceProfile(profile)
        let oldPresent = ProfileSwitchConfirmation.present
        let oldSpacers = ProfileSwitchConfirmation.presentWithSpacerNotice
        let oldFront = ProfileSwitchConfirmation.isSettingsInFront
        let oldHook = ProfileSwitchConfirmation.announce
        defer {
            ProfileSwitchConfirmation.present = oldPresent
            ProfileSwitchConfirmation.presentWithSpacerNotice = oldSpacers
            ProfileSwitchConfirmation.isSettingsInFront = oldFront
            ProfileSwitchConfirmation.announce = oldHook
        }
        Defaults.set(true, forKey: .confirmProfileSwitches)
        var shown: [String] = []
        var withSpacerNotice: [String] = []
        var hooks: [String] = []
        ProfileSwitchConfirmation.present = { shown.append($0) }
        ProfileSwitchConfirmation.presentWithSpacerNotice = { withSpacerNotice.append($0) }
        ProfileSwitchConfirmation.isSettingsInFront = { false }
        ProfileSwitchConfirmation.announce = { hooks.append($0.profileName) }

        let backups = FileManager.default.temporaryDirectory.appending(path: "ExternalApplyBackups-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: backups) }
        // A hosted test has no layout engine to pass the preflight and saves no backups of its own (PRF-019).
        let intent = try await ProfileApplication.$testInput.withValue(.admitting(backupsIn: backups)) {
            try await ApplyProfileIntent.applyProfile(id: desk, to: appState)
        }
        #expect(intent.profile.id == desk)
        #expect(controller.record.members(of: .hidden) == landed)
        #expect(controller.record.assignedSection(of: alias) == nil)
        #expect(shown == ["Desk"] && withSpacerNotice.isEmpty)
        // Restore exactly the starting record. Both routes must independently exercise the placement or migration.
        controller.applyProfileLayout(itemSectionMap: [:], itemOrder: initial)
        #expect(controller.record.members(of: legacy ? .hidden : .alwaysHidden) == asked)
        let urlApplied = try await ProfileApplication.$testInput.withValue(.admitting(backupsIn: backups)) {
            try await SettingsURIHandler.LauncherEnvironment(appState: appState).applyProfile(desk, .manual(.uri), nil)
        }
        #expect(urlApplied.fullyApplied)
        #expect(controller.record.members(of: .hidden) == landed)
        #expect(controller.record.assignedSection(of: alias) == nil)
        #expect(hooks == ["Desk", "Desk"])
        #expect(shown == ["Desk", "Desk"] && withSpacerNotice.isEmpty)
        withExtendedLifetime(fixture) {}
    }

    @Test("The spacer notice joins the named confirmation only for a permitted human switch with a live correction")
    func spacerNoticeHonorsConfirmationGates() {
        var named: [String] = [], withNotice: [String] = []
        let present = ProfileSwitchConfirmation.present
        let presentWithNotice = ProfileSwitchConfirmation.presentWithSpacerNotice
        let inFront = ProfileSwitchConfirmation.isSettingsInFront
        let announce = ProfileSwitchConfirmation.announce
        defer {
            ProfileSwitchConfirmation.present = present
            ProfileSwitchConfirmation.presentWithSpacerNotice = presentWithNotice
            ProfileSwitchConfirmation.isSettingsInFront = inFront
            ProfileSwitchConfirmation.announce = announce
        }
        ProfileSwitchConfirmation.present = { named.append($0) }
        ProfileSwitchConfirmation.presentWithSpacerNotice = { withNotice.append($0) }
        ProfileSwitchConfirmation.announce = { _ in }
        let event = ProfileSwitch(profileID: UUID(), profileName: "Desk", previousProfileID: nil, previousProfileName: nil)

        ProfileSwitchConfirmation.isSettingsInFront = { true }
        ProfileSwitchConfirmation.switchFinished(event, requested: true, spacersKeptVisible: true)
        ProfileSwitchConfirmation.isSettingsInFront = { false }
        Defaults.set(false, forKey: .confirmProfileSwitches)
        ProfileSwitchConfirmation.switchFinished(event, requested: true, spacersKeptVisible: true)
        Defaults.set(true, forKey: .confirmProfileSwitches)
        ProfileSwitchConfirmation.switchFinished(event, requested: false, spacersKeptVisible: true)
        #expect(named.isEmpty && withNotice.isEmpty)

        LayoutBackups.$automatic.withValue(true) {
            ProfileSwitchConfirmation.switchFinished(event, requested: true, spacersKeptVisible: true)
        }
        ProfileSwitchConfirmation.$externalRequest.withValue(true) {
            ProfileSwitchConfirmation.switchFinished(event, requested: true, spacersKeptVisible: true)
        }
        ProfileSwitchConfirmation.switchFinished(event, requested: true, spacersKeptVisible: true)
        ProfileSwitchConfirmation.switchFinished(event, requested: true, spacersKeptVisible: false)
        #expect(named == ["Desk", "Desk", "Desk"])
        #expect(withNotice == ["Desk"])
    }

    @Test("Modules still hear every finished switch, confirmed or not")
    func modulesStillHear() async throws {
        var announced: [String] = []
        let announce = ProfileSwitchConfirmation.announce
        defer { ProfileSwitchConfirmation.announce = announce }
        ProfileSwitchConfirmation.announce = { announced.append($0.profileName) }
        Defaults.set(false, forKey: .confirmProfileSwitches)
        let shown = try await confirmations(seeding: ["Work", "Home"]) { manager, appState in
            try manager.switchToProfile(id: id("Work", in: manager), on: appState, relaunchesApps: false, confirms: false)
            _ = await manager.layoutTask?.value
            try manager.switchToProfile(id: id("Home", in: manager), on: appState, relaunchesApps: false)
        }
        #expect(shown.isEmpty)
        #expect(announced == ["Work", "Home"])
    }
}
