//
//  StartupProfileTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import Testing
@testable import Thaw

@MainActor
@Suite("Startup profile", .serialized, .scratchDefaults)
struct StartupProfileTests {
    typealias Harness = ProfileManagerFocusRestoreTests.Harness

    @Test("The picker saves one local choice, independently of reapplying the active layout")
    func picker() throws {
        try ProfileTestDirectory.withManager(seeding: ["Home", "Work"]) { manager, directory in
            var message: String?
            let row = StartupProfilePicker(
                profileManager: manager,
                errorMessage: Binding { message } set: { message = $0 },
                remote: nil
            )
            let home = manager.profiles[0].id, work = manager.profiles[1].id
            #expect(row.selection.wrappedValue == nil)
            row.selection.wrappedValue = work
            #expect(row.selection.wrappedValue == work)
            row.selection.wrappedValue = home
            try manager.renameProfile(id: home, to: "Office")
            let reloaded = ProfileManager(profilesDirectory: directory)
            #expect(StartupProfile.selected(in: reloaded.profiles)?.id == home)
            #expect(!reloaded.profiles[0].reappliesAtLaunch)
            #expect(manager.activeProfileID == nil && manager.layoutTask == nil)
            row.selection.wrappedValue = nil
            #expect(StartupProfile.selected(in: ProfileManager(profilesDirectory: directory).profiles) == nil)
            #expect(message == nil)
        }
    }

    @Test("A stale selection, bad profile file or failed manifest save keeps the previous choice")
    func failedEdits() throws {
        try ProfileTestDirectory.withManager(seeding: ["Home", "Work"]) { manager, _ in
            let home = manager.profiles[0].id, work = manager.profiles[1].id
            try ProfileListEdit.startup(home).apply(to: manager)
            #expect(throws: (any Error).self) { try ProfileListEdit.startup(UUID()).apply(to: manager) }
            try Data("broken".utf8).write(to: manager.profileURL(for: work))
            #expect(throws: (any Error).self) { try ProfileListEdit.startup(work).apply(to: manager) }
            try FileManager.default.removeItem(at: manager.manifestURL)
            try FileManager.default.createDirectory(at: manager.manifestURL, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) { try ProfileListEdit.startup(nil).apply(to: manager) }
            #expect(throws: (any Error).self) { try manager.deleteProfile(id: home) }
            #expect(try manager.loadProfile(id: home).id == home)
            #expect(StartupProfile.selected(in: manager.profiles)?.id == home)
        }
    }

    @Test("The startup choice stays out of copies and exports, and an import cannot claim it")
    func transfer() throws {
        try ProfileTestDirectory.withManager(seeding: ["Home"]) { manager, directory in
            let home = manager.profiles[0].id
            try ProfileListEdit.startup(home).apply(to: manager)
            try manager.duplicateProfile(id: home, newName: "Copy")
            let file = directory.appending(path: "Export.json")
            try manager.exportProfile(id: home, to: file)
            let json = try Data(contentsOf: file)
            #expect(!String(decoding: json, as: UTF8.self).contains("isStartupProfile"))
            var bundle = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
            var entries = try #require(bundle["entries"] as? [[String: Any]])
            entries[0]["isStartupProfile"] = true
            bundle["entries"] = entries
            try manager.importProfile(fromContents: JSONSerialization.data(withJSONObject: bundle))
            #expect(manager.profiles.count == 3)
            #expect(StartupProfile.selected(in: manager.profiles)?.id == home)
            #expect(manager.activeProfileID == nil && manager.layoutTask == nil)
        }
    }

    @Test("Deleting clears the choice and undo respects a newer selection, even None", arguments: [false, true])
    func deleteAndUndo(clear: Bool) throws {
        try ProfileTestDirectory.withManager(seeding: ["Home", "Work"]) { manager, directory in
            let home = manager.profiles[0].id, work = manager.profiles[1].id
            try ProfileListEdit.startup(home).apply(to: manager)
            let undo = try ProfileUndoStep.delete(id: home).apply(to: manager)
            #expect(StartupProfile.selected(in: ProfileManager(profilesDirectory: directory).profiles) == nil)
            let redo = try undo.apply(to: manager)
            #expect(StartupProfile.selected(in: manager.profiles)?.id == home)
            let again = try redo.apply(to: manager)
            try ProfileListEdit.startup(work).apply(to: manager)
            if clear { try ProfileListEdit.startup(nil).apply(to: manager) }
            _ = try again.apply(to: manager)
            #expect(StartupProfile.selected(in: ProfileManager(profilesDirectory: directory).profiles)?.id == (clear ? nil : work))
        }
    }

    private func run(
        activeAtQuit: String? = nil, reapply: Bool = false, _ body: (Harness) async throws -> Void
    ) async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["Home", "Work", "Focus"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = ProfileManager(profilesDirectory: directory)
        let home = manager.profiles[0].id
        try ProfileListEdit.startup(home).apply(to: manager)
        manager.setLayoutBehavior(reappliesAtLaunch: reapply, forProfileID: home)
        ProfileLaunchApply.Record().lastActiveProfileID = manager.profiles.first { $0.name == activeAtQuit }?.id
        let h = try Harness(seeding: [], directory: directory, launching: true)
        let present = ProfileSwitchConfirmation.present
        defer { ProfileSwitchConfirmation.present = present }
        ProfileSwitchConfirmation.present = { h.shown.append($0) }
        try await ProfileManager.$automaticSwitchRecorder.withValue({ h.switches.append(($0, $1)) }) {
            try await body(h)
            await h.settle()
        }
    }

    @Test("An unbound display uses the choice once, without restarting apps or showing the HUD")
    func unbound() async throws {
        try await run(activeAtQuit: "Work") { h in
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("Home"))
            #expect(h.switches.map(\.relaunchesApps) == [false])
            #expect(h.shown.isEmpty)
            await h.manager.applyStartupProfile()
            await h.manager.endFocusSession(atLaunch: false)
            #expect(h.switches.count == 1)
        }
    }

    @Test("The launch gate keeps the live layout unless reapplying is on", arguments: [false, true])
    func activeAtQuit(reapply: Bool) async throws {
        try await run(activeAtQuit: "Home", reapply: reapply) { h in
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("Home"))
            #expect(h.switches.count == (reapply ? 1 : 0))
        }
    }

    @Test("Space and display bindings win, even when their profile is unreadable", arguments: [false, true])
    func bindings(space: Bool) async throws {
        try await run { h in
            h.manager.setAssociatedDisplay(uuid: h.displayUUID, forProfileID: h.id("Work"))
            if space {
                h.manager.setAssociatedSpace(key: h.spaceKey, forProfileID: h.id("Focus"))
                try FileManager.default.removeItem(at: h.manager.profileURL(for: h.id("Focus")))
            }
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == (space ? nil : h.id("Work")))
        }
    }

    @Test("An active Focus wins and the previous profile comes back after the Focus ends")
    func focusWins() async throws {
        try await run(activeAtQuit: "Work") { h in
            h.systemProfileID = h.id("Focus").uuidString
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("Focus"))
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("Work"))
        }
    }

    @Test("A Focus that ended while quit restores its profile before considering the startup choice")
    func focusRestoreWins() async throws {
        try await run(activeAtQuit: "Focus") { h in
            h.manager.focusSessions.set(.init(applied: h.id("Focus"), restoreTo: h.id("Work"), choiceAtStart: nil))
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("Work"))
        }
    }

    @Test("A newer Focus during either startup suspension wins", arguments: [false, true])
    func newerFocus(duringAnnouncement: Bool) async throws {
        try await run { h in
            h.manager.setAssociatedDisplay(uuid: h.displayUUID, forProfileID: h.id("Work"))
            let focus = h.id("Focus").uuidString
            if duringAnnouncement {
                h.systemProfileID = h.id("Home").uuidString
                h.manager.announceFocusAtLaunch = { [unowned h] in
                    await h.manager.applyFocusFilterProfile(requested: focus)
                }
            } else {
                h.manager.focusFilterSignal = FocusFilterSignal { [unowned h] in
                    await h.manager.applyFocusFilterProfile(requested: focus)
                    throw CocoaError(.featureUnsupported)
                }
            }
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("Focus"))
            #expect(h.manager.focusSessions.session?.applied == h.id("Focus"))
            #expect(h.switches.isEmpty)
        }
    }

    @Test("A later choice while reading Focus supersedes startup", arguments: [false, true])
    func newerChoice(manual: Bool) async throws {
        try await run { h in
            h.manager.focusFilterSignal = FocusFilterSignal { [unowned h] in
                if manual {
                    try await h.switchTo("Work")
                } else {
                    try ProfileListEdit.startup(h.id("Work")).apply(to: h.manager)
                }
                return nil
            }
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == (manual ? h.id("Work") : nil))
            #expect(h.switches.isEmpty)
        }
    }

    @Test("A profile that is already applying stays available until the apply completes")
    func deletionDuringApply() async throws {
        try await run { h in
            let id = h.id("Home")
            let coordinator = h.manager.applyCoordinator
            let key = coordinator.episodes.key(for: id, source: .startup, condition: "fixture")
            let request = ProfileApplyRequest(attemptID: UUID(), profileID: id, origin: .automatic(key))
            let task = coordinator.start(for: request) { request in
                #expect(coordinator.admit(request))
                #expect(throws: ProfilePageFailure.self) { try h.manager.deleteProfile(id: id) }
                return request.result(layout: .notRequested)
            }
            _ = await task.value
            #expect(StartupProfile.selected(in: h.manager.profiles)?.id == id)
            try h.manager.deleteProfile(id: id)
            #expect(StartupProfile.selected(in: h.manager.profiles) == nil)
        }
    }

    @Test("Clearing or deleting a startup choice cancels its queued retry", .barReadable, arguments: [false, true])
    func clearRetry(delete: Bool) async throws {
        try await run { h in
            let id = h.id("Home")
            try await queueRetry(h)
            let coordinator = h.manager.applyCoordinator
            #expect(coordinator.episodes.hasCondition(from: .startup))
            if delete {
                try h.manager.deleteProfile(id: id)
            } else {
                try ProfileListEdit.startup(nil).apply(to: h.manager)
            }
            #expect(!coordinator.episodes.hasCondition(from: .startup))
            #expect(!coordinator.retryAtReadableSettle())
            if let notice = coordinator.notice { await coordinator.dismissNotice(for: notice.attemptID) }
        }
    }

    private func prepareLayout(_ h: Harness) throws {
        h.appState.itemManager.appState = h.appState
        h.appState.menuBarManager.sectionController = RecordingSectionController(order: [:])
        var profile = try h.manager.loadProfile(id: h.id("Home"))
        profile.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.pin"]
        try h.manager.replaceProfile(profile)
    }

    private func queueRetry(_ h: Harness) async throws {
        try prepareLayout(h)
        let result = await ProfileApplication.$testInput.withValue(.unreadableBar(in: h.directory)) {
            await h.manager.applyStartupProfile()
            return await h.manager.layoutTask?.value
        }
        try #require(result?.retryPending == true)
        #expect(!h.manager.launchGate.isLaunching)
    }

    @Test("A successful startup retry stays silent after launch", .barReadable)
    func retryDoesNotConfirm() async throws {
        try await run { h in
            Defaults.set(true, forKey: .confirmProfileSwitches)
            let inFront = ProfileSwitchConfirmation.isSettingsInFront
            defer { ProfileSwitchConfirmation.isSettingsInFront = inFront }
            ProfileSwitchConfirmation.isSettingsInFront = { false }
            try await queueRetry(h)
            await ProfileApplication.$testInput.withValue(.admitting(backupsIn: h.directory)) {
                #expect(h.manager.applyCoordinator.retryAtReadableSettle())
                await h.settle()
            }
            #expect(h.manager.activeProfileID == h.id("Home"))
            #expect(h.shown.isEmpty)
        }
    }

    enum Change: CaseIterable { case edit, deleteFile, replaceFile, unreadableManifest, space, display, focus, active }

    @Test("A waiting startup choice yields to updated files and higher-priority bindings", .barReadable, arguments: Change.allCases)
    func staleRetry(change: Change) async throws {
        try await run { h in
            try await queueRetry(h)
            let home = h.id("Home"), work = h.id("Work")
            let file = h.manager.profileURL(for: home)
            switch change {
            case .edit:
                var profile = try h.manager.loadProfile(id: home)
                // Even a save in the same second, with the same identity and date, changes the queued layout.
                profile.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.new"]
                try h.manager.replaceProfile(profile)
            case .deleteFile: try FileManager.default.removeItem(at: file)
            case .replaceFile: try Data(contentsOf: h.manager.profileURL(for: work)).write(to: file)
            case .unreadableManifest: try Data("bad".utf8).write(to: h.manager.manifestURL)
            case .space: h.manager.setAssociatedSpace(key: h.spaceKey, forProfileID: work)
            case .display: h.manager.setAssociatedDisplay(uuid: h.displayUUID, forProfileID: work)
            case .focus: h.manager.focusFilterActive = true
            case .active: h.manager.activeProfileID = work
            }
            let coordinator = h.manager.applyCoordinator
            #expect(!coordinator.retryAtReadableSettle())
            #expect(h.manager.layoutTask == nil)
            #expect(h.manager.activeProfileID == (change == .active ? work : nil))
            #expect(!coordinator.episodes.hasCondition(from: .startup))
            if let notice = coordinator.notice { await coordinator.dismissNotice(for: notice.attemptID) }
        }
    }

    @Test("A new binding while the backup runs cancels either startup admission", .barReadable, arguments: [false, true])
    func bindingDuringBackup(retry: Bool) async throws {
        try await run { h in
            if retry {
                try await queueRetry(h)
            } else {
                try prepareLayout(h)
            }
            var input = ProfileApplication.TestInput.admitting(backupsIn: h.directory)
            input.beforeBackup = {
                h.manager.setAssociatedSpace(key: h.spaceKey, forProfileID: h.id("Work"))
            }
            let result = await ProfileApplication.$testInput.withValue(input) {
                if retry {
                    #expect(h.manager.applyCoordinator.retryAtReadableSettle())
                } else {
                    await h.manager.applyStartupProfile()
                }
                return await h.manager.layoutTask?.value
            }
            #expect(result?.layout == .superseded)
            #expect(result?.settings == .untouched)
            #expect(h.manager.activeProfileID == nil)
        }
    }

    enum Refusal: CaseIterable { case disabled, focusRead, unknownSpace, unknownDisplay, missingFile, wrongFile }

    @Test("The startup choice requires readable state", arguments: Refusal.allCases)
    func refuses(reason: Refusal) async throws {
        try await run(activeAtQuit: "Home") { h in
            let home = h.manager.profileURL(for: h.id("Home"))
            switch reason {
            case .disabled: ProfilesFeature().isOn = false
            case .focusRead: h.readFails = true
            case .unknownSpace:
                h.manager.setAssociatedSpace(key: "S", forProfileID: h.id("Work"))
                h.spaceKey = nil
            case .unknownDisplay:
                h.manager.setAssociatedDisplay(uuid: "D", forProfileID: h.id("Work"))
                h.displayUUID = nil
            case .missingFile: try FileManager.default.removeItem(at: home)
            case .wrongFile: try Data(contentsOf: h.manager.profileURL(for: h.id("Work"))).write(to: home)
            }
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == nil && h.switches.isEmpty)
        }
    }
}
