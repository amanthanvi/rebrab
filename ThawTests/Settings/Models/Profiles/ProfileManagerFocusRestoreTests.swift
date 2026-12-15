//
//  ProfileManagerFocusRestoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// PRF-007 and PRF-015: when a Focus ends, the profile from before it comes back, unless you switched during the Focus
/// or the Space or display changed. Every test drives the Focus through the fake signal, where the bar is through the
/// `place` seam, and keeps the session and the launch record in scratch defaults.
@MainActor
@Suite("Profile restored after a Focus", .serialized, .scratchDefaults)
struct ProfileManagerFocusRestoreTests {
    /// One manager on a seeded directory, with every seam replaced and what they saw recorded.
    @MainActor
    final class Harness {
        let manager: ProfileManager
        let directory: URL
        let appState: AppState
        var spaceKey: String? = "space-A"
        var displayUUID: String? = "display-1"
        var systemProfileID: String?
        var readFails = false
        var switches: [(id: UUID, relaunchesApps: Bool)] = []
        var shown: [String] = []
        var announced = 0

        init(seeding names: [String], directory: URL? = nil, launching: Bool = false) throws {
            self.directory = try directory ?? ProfileTestDirectory.make(seeding: names)
            manager = ProfileManager(
                profilesDirectory: self.directory,
                launchRecord: ProfileLaunchApply.Record(),
                focusSessionRecord: FocusSessionStore.Record()
            )
            appState = try Self.makeAppState()
            manager.appState = appState
            manager.place = { [unowned self] in (spaceKey, displayUUID) }
            manager.focusFilterSignal = FocusFilterSignal { [unowned self] in
                if readFails { throw CocoaError(.featureUnsupported) }
                return systemProfileID
            }
            manager.announceFocusAtLaunch = { [unowned self] in announced += 1 }
            manager.focusSessions.load()
            if !launching {
                manager.launchGate.close()
            }
        }

        func id(_ name: String) -> UUID {
            manager.profiles.first { $0.name == name }!.id
        }

        /// An AppState whose spacing already matches the values on disk, so an apply writes no spacing.
        private static func makeAppState() throws -> AppState {
            let appState = AppState()
            let offset = (DisplaySettingsManager.currentSystemSpacing() ?? 16) - 16
            try #require(appState.spacingManager.isOnDisk(offset: offset))
            appState.spacingManager.offset = offset
            appState.spacingManager.spacingApplyMode = .writeOnly
            return appState
        }

        func settle() async {
            _ = await manager.layoutTask?.value
        }

        func focusStarts(_ name: String) async {
            systemProfileID = id(name).uuidString
            await manager.handleFocusFilterSignal()
            await settle()
        }

        func focusEnds() async {
            systemProfileID = nil
            await manager.handleFocusFilterSignal()
            await settle()
        }

        /// A switch the Focus didn't make: a shortcut, the menu, Shortcuts or a link all come here.
        func switchTo(_ name: String) async throws {
            try manager.switchToProfile(id: id(name), on: appState)
            await settle()
        }

        var storedSession: FocusProfileSession? {
            FocusSessionStore.Record().session
        }
    }

    /// Runs body with the HUD and the automatic switches recorded, and puts the HUD back after.
    private func run(
        seeding names: [String],
        launching: Bool = false,
        before: () throws -> Void = {},
        _ body: (Harness) async throws -> Void
    ) async throws {
        try before()
        let harness = try Harness(seeding: names, launching: launching)
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        let present = ProfileSwitchConfirmation.present, inFront = ProfileSwitchConfirmation.isSettingsInFront
        defer {
            ProfileSwitchConfirmation.present = present
            ProfileSwitchConfirmation.isSettingsInFront = inFront
        }
        ProfileSwitchConfirmation.present = { harness.shown.append($0) }
        ProfileSwitchConfirmation.isSettingsInFront = { false }
        Defaults.set(true, forKey: .confirmProfileSwitches)
        try await ProfileManager.$automaticSwitchRecorder.withValue({ harness.switches.append(($0, $1)) }) {
            try await body(harness)
        }
    }

    /// P0 is in place; the Focus will ask for F.
    private func start(_ h: Harness, inPlace name: String = "P0") {
        h.manager.activeProfileID = h.id(name)
    }

    // MARK: The restore

    // The apply's own readiness check after its backup runs in tests too (item 5), so these say the bar can be read.
    @Test("A mixed Focus apply restores the previous profile after relaunch", .barReadable)
    func focusEndRestoresAfterMixedApplyAndRelaunch() async throws {
        let first = try Harness(seeding: ["A", "F"])
        defer { try? FileManager.default.removeItem(at: first.directory) }
        first.manager.activeProfileID = first.id("A")
        var profile = try first.manager.loadProfile(id: first.id("F"))
        profile.menuBarLayout.itemOrder = ["visible": ["com.example.work:Work"]]
        try first.manager.replaceProfile(profile)

        let inputs = ProfileApplication.TestInput(preflight: { nil }, backupFolder: first.directory)
        await ProfileApplication.$testInput.withValue(inputs) { await first.focusStarts("F") }
        #expect(first.manager.activeProfileID == nil)
        let owner = try #require(first.manager.profileSettingsOwner)
        #expect(first.storedSession?.settingsOwner == owner && first.storedSession?.restoreTo == first.id("A"))

        await ProfileApplication.$testInput.withValue(inputs) { await first.focusStarts("F") }
        #expect(first.manager.profileSettingsOwner == owner)
        let relaunched = try Harness(seeding: [], directory: first.directory, launching: true)
        #expect(relaunched.manager.activeProfileID == nil)
        await relaunched.focusEnds()
        #expect(relaunched.manager.activeProfileID == first.id("A"))
        #expect(relaunched.storedSession == nil)
        if let notice = first.manager.applyCoordinator.notice {
            await first.manager.applyCoordinator.dismissNotice(for: notice.attemptID)
        }
    }

    @Test("T1: with nothing bound, the profile from before the Focus comes back, and may restart apps as the Focus did")
    func restores() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            start(h)
            await h.focusStarts("F")
            #expect(h.manager.activeProfileID == h.id("F"))
            #expect(h.storedSession == FocusProfileSession(
                applied: h.id("F"), restoreTo: h.id("P0"), choiceAtStart: .display(uuid: "display-1"),
                settingsOwner: h.manager.profileSettingsOwner
            ))

            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
            #expect(h.switches.map(\.id) == [h.id("P0")])
            #expect(h.switches.last?.relaunchesApps == true)
            #expect(!h.manager.focusFilterActive)
        }
    }

    @Test("A repeated Focus-ended signal cannot cancel the restore while its backup is pending", .barReadable)
    func duplicateFocusEndDoesNotCancelRestore() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            start(h)
            await h.focusStarts("F")
            var previous = try h.manager.loadProfile(id: h.id("P0"))
            previous.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.pin"]
            try h.manager.replaceProfile(previous)
            h.appState.itemManager.appState = h.appState
            h.appState.menuBarManager.sectionController = RecordingSectionController(order: [:])

            let (entered, enteredAnswer) = AsyncStream<Void>.makeStream()
            let (resume, resumeAnswer) = AsyncStream<Void>.makeStream()
            let input = ProfileApplication.TestInput(preflight: { nil }, backupFolder: h.directory, beforeBackup: {
                enteredAnswer.yield(())
                for await _ in resume { break }
            }, verify: { .applied(limits: []) })
            await ProfileApplication.$testInput.withValue(input) {
                h.systemProfileID = nil
                #expect(await h.manager.handleFocusFilterSignal() == .ended(.restore(h.id("P0"))))
                for await _ in entered { break }
                #expect(await h.manager.handleFocusFilterSignal() == .ignored)
                resumeAnswer.yield(())
                await h.settle()
            }
            enteredAnswer.finish()
            resumeAnswer.finish()
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }

    @Test("The Focus profile's own reapply keeps the token needed to restore the earlier profile")
    func focusReapplyKeepsRestoreOwnership() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            start(h)
            await h.focusStarts("F")
            let owner = try #require(h.manager.profileSettingsOwner)
            h.manager.reapplyActiveProfile()
            await h.settle()
            #expect(h.manager.profileSettingsOwner == owner)
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }

    @Test("A Focus refusal before effects needs no restore when the Focus ends")
    func rejectedFocusDoesNotNeedRestore() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            start(h)
            var candidate = try h.manager.loadProfile(id: h.id("F"))
            candidate.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.pin"]
            try h.manager.replaceProfile(candidate)
            let input = ProfileApplication.TestInput(preflight: { .missingGrant }, backupFolder: h.directory, beforeBackup: {
                Issue.record("A refused attempt must not capture the bar")
            })
            await ProfileApplication.$testInput.withValue(input) { await h.focusStarts("F") }
            #expect(h.manager.activeProfileID == h.id("P0") && h.storedSession == nil)
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0") && h.switches.isEmpty)
        }
    }

    @Test("T2: a switch you make during the Focus stays when it ends")
    func yoursStays() async throws {
        try await run(seeding: ["P0", "F", "M"]) { h in
            start(h)
            await h.focusStarts("F")
            try await h.switchTo("M")
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("M"))
            #expect(h.switches.isEmpty)
        }
    }

    @Test("T3: switching to M and back to the Focus's profile by hand isn't an override: the end restores P0")
    func backToTheFocusProfile() async throws {
        try await run(seeding: ["P0", "F", "M"]) { h in
            start(h)
            await h.focusStarts("F")
            try await h.switchTo("M")
            try await h.switchTo("F")
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }

    @Test("T4: a trigger that switches to T and back to F during the Focus leaves nothing behind: the end restores P0")
    func triggerInsideTheFocus() async throws {
        try await run(seeding: ["P0", "F", "T"]) { h in
            start(h)
            await h.focusStarts("F")
            try await h.manager.applyProfileAwaitingLayout(id: h.id("T"), to: h.appState)
            try await h.manager.applyProfileAwaitingLayout(id: h.id("F"), to: h.appState)
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }

    @Test("T5: a Space that changed during the Focus brings its profile, through the Space path")
    func changedSpace() async throws {
        try await run(seeding: ["P0", "F", "S"]) { h in
            h.manager.setAssociatedSpace(key: "space-B", forProfileID: h.id("S"))
            start(h)
            await h.focusStarts("F")
            h.spaceKey = "space-B"
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("S"))
            #expect(h.switches.map(\.id) == [h.id("S")])
            #expect(h.switches.last?.relaunchesApps == true, "the Space path's own default")
        }
    }

    @Test("T6: an unchanged binding doesn't beat the profile you had chosen over it before the Focus")
    func unchangedBinding() async throws {
        try await run(seeding: ["P0", "F", "S"]) { h in
            h.manager.setAssociatedSpace(key: "space-A", forProfileID: h.id("S"))
            start(h)
            await h.focusStarts("F")
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }

    @Test("T7a: one Focus following another restores the profile from before the first")
    func focusToFocus() async throws {
        try await run(seeding: ["P0", "F1", "F2"]) { h in
            start(h)
            await h.focusStarts("F1")
            await h.focusStarts("F2")
            #expect(h.manager.activeProfileID == h.id("F2"))
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }

    @Test("T7b: your switch during the first Focus is what the second Focus's end restores")
    func focusToFocusAfterYours() async throws {
        try await run(seeding: ["P0", "F1", "F2", "M"]) { h in
            start(h)
            await h.focusStarts("F1")
            try await h.switchTo("M")
            await h.focusStarts("F2")
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("M"))
        }
    }

    // MARK: Launches

    @Test("T8a: a relaunch while the Focus is on keeps F through the launch gate, with no apply and no HUD; its end restores P0")
    func relaunchMidFocus() async throws {
        let names = ["P0", "F"]
        let directory = try ProfileTestDirectory.make(seeding: names)
        defer { try? FileManager.default.removeItem(at: directory) }
        // The first run: P0, then Focus F.
        let first = try Harness(seeding: names, directory: directory)
        first.manager.activeProfileID = first.id("P0")
        await first.focusStarts("F")
        try #require(ProfileLaunchApply.Record().lastActiveProfileID == first.id("F"))

        let second = try Harness(seeding: names, directory: directory, launching: true)
        second.systemProfileID = second.id("F").uuidString
        await ProfileManager.$automaticSwitchRecorder.withValue({ second.switches.append(($0, $1)) }) {
            await second.manager.applyStartupProfile()
            await second.settle()
        }
        #expect(second.manager.activeProfileID == second.id("F"), "kept by the gate")
        #expect(second.manager.layoutTask == nil && second.switches.isEmpty, "F wasn't applied again")
        #expect(second.manager.focusFilterActive)
        #expect(second.announced == 1)

        await second.focusEnds()
        #expect(second.manager.activeProfileID == second.id("P0"))
    }

    @Test("T8b: the guard path: a Focus asking for the profile in place keeps nothing to restore, and its end applies the display's profile")
    func guardPath() async throws {
        try await run(seeding: ["P0", "F", "D"]) { h in
            h.manager.setAssociatedDisplay(uuid: "display-1", forProfileID: h.id("D"))
            start(h, inPlace: "F")
            await h.focusStarts("F")
            #expect(h.storedSession?.restoreTo == nil)
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("D"))
            #expect(h.switches.map(\.id) == [h.id("D")])
            #expect(h.switches.last?.relaunchesApps == false, "docking never restarts apps")
        }
    }

    @Test("T9a and the post: a launch under a Focus takes the Focus path and posts the filter's notification once")
    func launchUnderAFocus() async throws {
        try await run(seeding: ["P0", "F"], launching: true, before: { ProfileLaunchApply.Record().lastActiveProfileID = nil }) { h in
            h.systemProfileID = h.id("F").uuidString
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("F"))
            #expect(h.manager.focusFilterActive)
            #expect(h.announced == 1)
        }
    }

    @Test("T9b: a Focus that ended while Rebrab was quit: the launch restores P0 through the gate, with no HUD, and clears the session")
    func launchAfterTheFocusEnded() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["P0", "F"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = try Harness(seeding: [], directory: directory)
        let p0 = probe.id("P0"), focus = probe.id("F")
        ProfileLaunchApply.Record().lastActiveProfileID = focus
        FocusSessionStore.Record().session = FocusProfileSession(applied: focus, restoreTo: p0, choiceAtStart: .display(uuid: "display-1"))

        let h = try Harness(seeding: [], directory: directory, launching: true)
        let present = ProfileSwitchConfirmation.present
        defer { ProfileSwitchConfirmation.present = present }
        ProfileSwitchConfirmation.present = { h.shown.append($0) }
        await h.manager.applyStartupProfile()
        await h.settle()
        #expect(h.manager.activeProfileID == p0)
        #expect(h.shown.isEmpty, "the launch's own switch confirms nothing, as every launch switch")
        #expect(h.storedSession == nil)
        #expect(h.announced == 0)
    }

    @Test("T9c: a launch whose Focus read fails keeps the session and runs today's fallback, not the restore")
    func launchReadFails() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["P0", "F"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = try Harness(seeding: [], directory: directory)
        let session = FocusProfileSession(applied: probe.id("F"), restoreTo: probe.id("P0"), choiceAtStart: .display(uuid: "display-1"))
        ProfileLaunchApply.Record().lastActiveProfileID = probe.id("F")
        FocusSessionStore.Record().session = session

        let h = try Harness(seeding: [], directory: directory, launching: true)
        h.readFails = true
        await h.manager.applyStartupProfile()
        await h.settle()
        #expect(h.manager.activeProfileID != probe.id("P0"))
        #expect(h.storedSession == session)
        #expect(h.manager.focusSessions.session == session)
    }

    // MARK: What can't be restored

    @Test("T10: a profile from before that was deleted falls back to the display's profile")
    func deletedRestore() async throws {
        try await run(seeding: ["P0", "F", "D"]) { h in
            h.manager.setAssociatedDisplay(uuid: "display-1", forProfileID: h.id("D"))
            start(h)
            await h.focusStarts("F")
            try h.manager.deleteProfile(id: h.id("P0"))
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("D"))
            #expect(h.switches.last?.relaunchesApps == false)
        }
    }

    @Test("N7: a profile from before whose file can't be read falls back to the display's profile")
    func unreadableRestore() async throws {
        try await run(seeding: ["P0", "F", "D"]) { h in
            h.manager.setAssociatedDisplay(uuid: "display-1", forProfileID: h.id("D"))
            start(h)
            await h.focusStarts("F")
            try FileManager.default.removeItem(at: h.directory.appendingPathComponent("\(h.id("P0").uuidString).json"))
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("D"))
            #expect(h.switches.map(\.id) == [h.id("D")])
        }
    }

    @Test("T11: with Profiles off the end switches nothing and clears the session; a launch with Profiles off clears it too")
    func profilesOff() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            start(h)
            await h.focusStarts("F")
            Defaults.set(false, forKey: .profilesEnabled)
            defer { Defaults.set(true, forKey: .profilesEnabled) }
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("F"))
            #expect(h.switches.isEmpty)
            #expect(h.storedSession == nil)

            FocusSessionStore.Record().session = FocusProfileSession(applied: h.id("F"), restoreTo: h.id("P0"), choiceAtStart: nil)
            h.manager.focusSessions.load()
            await h.manager.applyStartupProfile()
            #expect(h.storedSession == nil)
        }
    }

    // MARK: The HUD and the session's life

    @Test("T12: a restore shows the restored profile's name once; keeping yours shows nothing")
    func hud() async throws {
        try await run(seeding: ["P0", "F", "M"]) { h in
            start(h)
            await h.focusStarts("F")
            h.shown = []
            await h.focusEnds()
            #expect(h.shown == ["P0"])

            await h.focusStarts("F")
            try await h.switchTo("M")
            h.shown = []
            await h.focusEnds()
            #expect(h.shown.isEmpty)
        }
    }

    @Test("T13: the end clears the session; a later Focus starts afresh, and its end follows its own binding")
    func sessionCleared() async throws {
        try await run(seeding: ["P0", "F", "S"]) { h in
            h.manager.setAssociatedSpace(key: "space-B", forProfileID: h.id("S"))
            start(h)
            await h.focusStarts("F")
            await h.focusEnds()
            #expect(h.storedSession == nil)
            #expect(h.manager.focusSessions.session == nil)

            await h.focusStarts("F")
            #expect(h.storedSession?.restoreTo == h.id("P0"))
            h.spaceKey = "space-B"
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("S"))
        }
    }

    // MARK: The council's cases

    @Test("M1: after a launch that applied nothing, the profile at quit is the one restored; also when the Focus is on at launch")
    func launchRecordIsInPlace() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["P0", "F"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = try Harness(seeding: [], directory: directory)
        let p0 = probe.id("P0"), focus = probe.id("F")

        ProfileLaunchApply.Record().lastActiveProfileID = p0
        let h = try Harness(seeding: [], directory: directory, launching: true)
        await h.manager.applyStartupProfile()
        #expect(h.manager.activeProfileID == nil, "nothing bound, so the launch applied nothing")
        await h.focusStarts("F")
        #expect(h.storedSession?.restoreTo == p0)
        await h.focusEnds()
        #expect(h.manager.activeProfileID == p0)

        ProfileLaunchApply.Record().lastActiveProfileID = p0
        FocusSessionStore.Record().session = nil
        let onAtLaunch = try Harness(seeding: [], directory: directory, launching: true)
        onAtLaunch.systemProfileID = focus.uuidString
        await onAtLaunch.manager.applyStartupProfile()
        await onAtLaunch.settle()
        #expect(onAtLaunch.storedSession?.restoreTo == p0)
    }

    @Test("M2: a manager never set up, as in the Settings process, loads no session, and switching writes none")
    func notSetUp() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["P0", "F"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let stored = FocusProfileSession(applied: UUID(), restoreTo: UUID(), choiceAtStart: nil)
        FocusSessionStore.Record().session = stored
        let manager = ProfileManager(profilesDirectory: directory, launchRecord: ProfileLaunchApply.Record(), focusSessionRecord: FocusSessionStore.Record())
        #expect(manager.focusSessions.session == nil, "loaded only in performSetup")
        manager.activeProfileID = manager.profiles[0].id
        #expect(FocusSessionStore.Record().session == stored, "nothing but the Focus writes it")

        let plain = ProfileManager(profilesDirectory: directory)
        #expect(plain.focusSessions.record == nil, "a test directory gets no record unless one is given")
    }

    @Test("M4: deleting the Focus's profile isn't a choice: with or without Undo, the end restores P0")
    func deletionIsntYours() async throws {
        for undoes in [true, false] {
            try await run(seeding: ["P0", "F"]) { h in
                start(h)
                await h.focusStarts("F")
                let focus = h.id("F")
                let profile = try h.manager.loadProfile(id: focus)
                let index = try #require(h.manager.profiles.firstIndex { $0.id == focus })
                let metadata = h.manager.profiles[index]
                try h.manager.deleteProfile(id: focus)
                h.manager.activeProfileID = nil
                if undoes {
                    try h.manager.restoreProfile(profile, metadata: metadata, at: index, wasActive: true)
                }
                await h.focusEnds()
                #expect(h.manager.activeProfileID == h.id("P0"), "undone: \(undoes)")
            }
        }
    }

    @Test("M5: a profile created during the Focus counts as yours", .barReadable)
    func createIsYours() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            start(h)
            await h.focusStarts("F")
            let created = try h.manager.saveProfile(name: "N", from: h.appState)
            h.manager.activeProfileID = created
            await h.focusEnds()
            #expect(h.manager.activeProfileID == created)
        }
    }

    @Test("M6 and N3: a Space change to one bound to the Focus's own profile applies nothing and shows nothing")
    func bindingToTheActiveProfile() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            h.manager.setAssociatedSpace(key: "space-B", forProfileID: h.id("F"))
            start(h)
            await h.focusStarts("F")
            h.shown = []
            h.spaceKey = "space-B"
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("F"))
            #expect(h.manager.layoutTask == nil)
            #expect(h.switches.isEmpty && h.shown.isEmpty)
        }
    }

    @Test("M7: a display that changed during the Focus brings its profile without restarting apps")
    func changedDisplay() async throws {
        try await run(seeding: ["P0", "F", "Desk"]) { h in
            h.manager.setAssociatedDisplay(uuid: "display-2", forProfileID: h.id("Desk"))
            start(h)
            await h.focusStarts("F")
            h.displayUUID = "display-2"
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("Desk"))
            #expect(h.switches.map(\.id) == [h.id("Desk")])
            #expect(h.switches.last?.relaunchesApps == false)
        }
    }

    @Test("M9 and N4: your switch survives a relaunch under the same Focus and the Focus signalling again; the end keeps it")
    func yoursSurvivesARelaunch() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["P0", "F", "M"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = try Harness(seeding: [], directory: directory)
        let p0 = probe.id("P0"), focus = probe.id("F"), mine = probe.id("M")
        ProfileLaunchApply.Record().lastActiveProfileID = mine
        FocusSessionStore.Record().session = FocusProfileSession(applied: focus, restoreTo: p0, choiceAtStart: .display(uuid: "display-1"))

        let h = try Harness(seeding: [], directory: directory, launching: true)
        h.systemProfileID = focus.uuidString
        await h.manager.applyStartupProfile()
        await h.settle()
        #expect(h.manager.activeProfileID == mine, "kept through the gate")
        #expect(h.manager.focusFilterActive)
        #expect(h.storedSession?.applied == focus && h.storedSession?.restoreTo == p0)

        await h.manager.handleFocusFilterSignal()
        await h.settle()
        #expect(h.manager.activeProfileID == mine, "the Focus signalling again doesn't apply F over yours")

        await h.focusEnds()
        #expect(h.manager.activeProfileID == mine)
    }

    @Test("M10: a launch under a Focus, then its end and a Space-list change: the Space's binding doesn't apply over the restore")
    func spaceKeySetAtTheEnd() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["P0", "F", "S"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = try Harness(seeding: [], directory: directory)
        probe.manager.setAssociatedSpace(key: "space-A", forProfileID: probe.id("S"))
        ProfileLaunchApply.Record().lastActiveProfileID = probe.id("P0")

        let h = try Harness(seeding: [], directory: directory, launching: true)
        h.systemProfileID = h.id("F").uuidString
        await h.manager.applyStartupProfile()
        await h.settle()
        #expect(h.manager.lastActiveSpaceKey == nil)
        await h.focusEnds()
        #expect(h.manager.activeProfileID == h.id("P0"))
        await h.manager.checkSpaceAndAutoSwitch()
        await h.settle()
        #expect(h.manager.activeProfileID == h.id("P0"), "the Space hadn't changed")
    }

    @Test("M11: a session left over while no Focus filter is active ends when the system reports no Focus")
    func leftoverSessionEnds() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            FocusSessionStore.Record().session = FocusProfileSession(applied: h.id("F"), restoreTo: h.id("P0"), choiceAtStart: nil)
            h.manager.focusSessions.load()
            h.manager.activeProfileID = h.id("F")
            #expect(!h.manager.focusFilterActive)
            await h.focusEnds()
            #expect(h.storedSession == nil)
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }

    @Test("N1: a binding lost during the Focus leaves the choice unchanged, so P0 comes back")
    func lostBinding() async throws {
        try await run(seeding: ["P0", "F", "D"]) { h in
            h.manager.setAssociatedDisplay(uuid: "display-1", forProfileID: h.id("D"))
            start(h)
            await h.focusStarts("F")
            h.manager.setAssociatedDisplay(uuid: nil, forProfileID: h.id("D"))
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }

    /// A profile holds one Space key (ProfileAssociations.assignSpace), so two Spaces can't share one profile; this is
    /// the case the council's "two Spaces" item reaches: the choice leaves a bound Space for one with no profile.
    @Test("N2: moving from a bound Space to an unbound one changes the choice, and the display with no profile applies nothing, as today")
    func choiceChangedToNothingBound() async throws {
        try await run(seeding: ["P0", "F", "S"]) { h in
            h.manager.setAssociatedSpace(key: "space-A", forProfileID: h.id("S"))
            start(h)
            await h.focusStarts("F")
            h.spaceKey = "space-B"
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("F"))
            #expect(h.switches.isEmpty)
        }
    }

    @Test("N6: a Space change during the Focus is held back, and its profile applies at the end")
    func spaceChangeHeldBack() async throws {
        try await run(seeding: ["P0", "F", "S"]) { h in
            h.manager.setAssociatedSpace(key: "space-B", forProfileID: h.id("S"))
            start(h)
            await h.focusStarts("F")
            h.spaceKey = "space-B"
            await h.manager.checkSpaceAndAutoSwitch()
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("F"), "the Focus outranks the Space while it's on")
            #expect(h.switches.isEmpty)
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("S"))
        }
    }

    @Test("N8: a second Focus that picks the profile from before: the end leaves it in place, with no second apply")
    func secondFocusPicksTheProfileFromBefore() async throws {
        try await run(seeding: ["P0", "F1"]) { h in
            start(h)
            await h.focusStarts("F1")
            await h.focusStarts("P0")
            #expect(h.manager.activeProfileID == h.id("P0"))
            h.switches = []
            h.shown = []
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
            #expect(h.switches.isEmpty && h.shown.isEmpty)
        }
    }

    @Test("N9: your switch, then a Focus that picks it: the end leaves it in place, with no second apply")
    func focusPicksYourSwitch() async throws {
        try await run(seeding: ["P0", "F", "P2"]) { h in
            start(h)
            await h.focusStarts("F")
            try await h.switchTo("P2")
            await h.focusStarts("P2")
            #expect(h.manager.activeProfileID == h.id("P2"))
            h.switches = []
            h.shown = []
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P2"))
            #expect(h.switches.isEmpty && h.shown.isEmpty)
        }
    }

    @Test("Each Focus signal returns what it did, which a testing launch logs naming profiles by id only")
    func signalOutcomes() async throws {
        try await run(seeding: ["P0", "F"]) { h in
            start(h)
            h.systemProfileID = h.id("F").uuidString
            #expect(await h.manager.handleFocusFilterSignal() == .requested(profileID: h.id("F").uuidString))
            await h.settle()
            h.systemProfileID = nil
            let ended = await h.manager.handleFocusFilterSignal()
            await h.settle()
            #expect(ended == .ended(.restore(h.id("P0"))))
            #expect(ended.logDescription == "restore \(h.id("P0").uuidString)")
            #expect(await h.manager.handleFocusFilterSignal() == .ignored, "no Focus on and no session left")
            #expect(ProfileManager.FocusSignalOutcome.ended(.keep).logDescription == "keep")
            #expect(ProfileManager.FocusSignalOutcome.ended(.revertToBinding).logDescription == "revertToBinding")
        }
    }

    @Test("N5: a Space key unknown at the start counts as unchanged, so P0 comes back, not the Space's profile")
    func unknownSpaceKey() async throws {
        try await run(seeding: ["P0", "F", "S"]) { h in
            h.manager.setAssociatedSpace(key: "space-A", forProfileID: h.id("S"))
            start(h)
            h.spaceKey = nil
            await h.focusStarts("F")
            #expect(h.storedSession?.choiceAtStart == nil)
            h.spaceKey = "space-A"
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("P0"))
        }
    }
}
