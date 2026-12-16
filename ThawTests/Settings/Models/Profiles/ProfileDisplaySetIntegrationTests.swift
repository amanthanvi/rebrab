//
//  ProfileDisplaySetIntegrationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Connected displays and automatic profiles", .serialized, .scratchDefaults)
struct ProfileDisplaySetIntegrationTests {
    private typealias Harness = ProfileManagerFocusRestoreTests.Harness

    private let laptop = ProfileDisplaySet.Display(id: "display-1", name: "Laptop")
    private let dock = ProfileDisplaySet.Display(id: "display-2", name: "Office")

    @Test("A Settings edit saves live names, rejects stale input, and can clear a disconnected combination")
    func edits() throws {
        let pair = try #require(ProfileDisplaySet([laptop, dock]))
        try ProfileTestDirectory.withManager(seeding: ["Desk", "Home"]) { manager, directory in
            let desk = manager.profiles[0].id, home = manager.profiles[1].id
            let edit = ProfileListEdit.displaySet(expected: pair.identifiers, profile: desk)
            let data = try JSONEncoder().encode(edit)
            let received = try JSONDecoder().decode(ProfileListEdit.self, from: data)
            #expect(received == edit)
            manager.connectedDisplaySet = { pair }
            try received.apply(to: manager)
            #expect(ProfileManager(profilesDirectory: directory).profiles[0].associatedDisplaySet == pair)
            let transfer = ProfileListEdit.displaySet(expected: pair.identifiers, profile: home)
            manager.connectedDisplaySet = { nil }
            #expect(throws: ProfilePageFailure.self) { try transfer.apply(to: manager) }
            manager.connectedDisplaySet = { ProfileDisplaySet([laptop]) }
            #expect(throws: ProfilePageFailure.self) { try transfer.apply(to: manager) }
            #expect(manager.profiles[0].associatedDisplaySet == pair)
            try ProfileListEdit.displaySet(expected: nil, profile: desk).apply(to: manager)
            #expect(ProfileManager(profilesDirectory: directory).profiles[0].associatedDisplaySet == nil)
        }
    }

    @Test("A failed save or missing profile never transfers the display combination")
    func failedEdit() throws {
        let pair = try #require(ProfileDisplaySet([laptop, dock]))
        try ProfileTestDirectory.withManager(seeding: ["Desk", "Home"]) { manager, _ in
            manager.connectedDisplaySet = { pair }
            try ProfileListEdit.displaySet(expected: pair.identifiers, profile: manager.profiles[0].id).apply(to: manager)
            let before = manager.profiles
            #expect(throws: (any Error).self) {
                try ProfileListEdit.displaySet(expected: pair.identifiers, profile: UUID()).apply(to: manager)
            }
            try FileManager.default.removeItem(at: manager.manifestURL)
            try FileManager.default.createDirectory(at: manager.manifestURL, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) {
                try ProfileListEdit.displaySet(expected: pair.identifiers, profile: before[1].id).apply(to: manager)
            }
            #expect(manager.profiles == before)
        }
    }

    @Test("Only an explicit profile export and import transfers the rule. Undo restores its ownership")
    func transfer() throws {
        let pair = try #require(ProfileDisplaySet([laptop, dock]))
        try ProfileTestDirectory.withManager(seeding: ["Office"]) { manager, directory in
            let office = manager.profiles[0].id
            manager.connectedDisplaySet = { pair }
            try ProfileListEdit.displaySet(expected: pair.identifiers, profile: office).apply(to: manager)
            try manager.duplicateProfile(id: office, newName: "Copy")
            #expect(manager.profiles.last?.associatedDisplaySet == nil)
            let exported = try manager.exportContents(id: office)
            try manager.importProfile(fromContents: exported.data)
            let loaded = ProfileManager(profilesDirectory: directory)
            #expect(loaded.profiles.compactMap(\.associatedDisplaySet) == [pair])
            #expect(loaded.profiles[0].associatedDisplaySet == nil)
            let imported = try #require(loaded.profiles.last)
            #expect(imported.associatedDisplaySet == pair)
            let undo = try ProfileUndoStep.delete(id: imported.id).apply(to: manager)
            try ProfileListEdit.displaySet(expected: pair.identifiers, profile: office).apply(to: manager)
            _ = try undo.apply(to: manager)
            #expect(manager.profiles[0].associatedDisplaySet == nil)
            #expect(manager.profiles.last?.associatedDisplaySet == pair)
        }
    }

    private func run(_ body: (Harness, ProfileDisplaySet) async throws -> Void) async throws {
        let h = try Harness(seeding: ["Laptop", "Desk", "Focus", "Fallback"], launching: true)
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let pair = try #require(ProfileDisplaySet([laptop, dock]))
        h.manager.connectedDisplaySet = { pair }
        try ProfileListEdit.displaySet(expected: pair.identifiers, profile: h.id("Desk")).apply(to: h.manager)
        h.manager.setAssociatedDisplay(uuid: laptop.id, forProfileID: h.id("Laptop"))
        try ProfileListEdit.startup(h.id("Fallback")).apply(to: h.manager)
        let present = ProfileSwitchConfirmation.present
        defer { ProfileSwitchConfirmation.present = present }
        ProfileSwitchConfirmation.present = { h.shown.append($0) }
        try await ProfileManager.$automaticSwitchRecorder.withValue({ h.switches.append(($0, $1)) }) {
            try await ProfileManager.$spacingApplyForTesting.withValue({ .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: []) }) {
                try await body(h, pair)
                await h.settle()
            }
        }
    }

    @Test("An exact match wins at launch and a changed combination wins at Focus end without moving the menu bar")
    func startupAndFocus() async throws {
        try await run { h, pair in
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == h.id("Desk"))
            #expect(h.switches.map(\.relaunchesApps) == [false])
            await h.focusStarts("Focus")
            #expect(h.storedSession?.choiceAtStart == .displaySet(identifiers: pair.identifiers))
            h.manager.connectedDisplaySet = { ProfileDisplaySet([laptop]) }
            await h.focusEnds()
            #expect(h.manager.activeProfileID == h.id("Laptop"))
            #expect(h.switches.last?.relaunchesApps == false)
        }
    }

    @Test("Partial display readings do not authorize the startup fallback")
    func unknownDisplaySet() async throws {
        try await run { h, _ in
            h.manager.setAssociatedDisplay(uuid: nil, forProfileID: h.id("Laptop"))
            h.manager.connectedDisplaySet = { nil }
            await h.manager.applyStartupProfile()
            await h.settle()
            #expect(h.manager.activeProfileID == nil)
            #expect(h.switches.isEmpty)
        }
    }

    @Test("A fresh display reading cancels a stale backup or readable retry before settings change", .barReadable, arguments: [false, true])
    func staleAttempt(retry: Bool) async throws {
        try await run { h, _ in
            h.appState.itemManager.appState = h.appState
            h.appState.menuBarManager.sectionController = RecordingSectionController(order: [:])
            var profile = try h.manager.loadProfile(id: h.id("Desk"))
            profile.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.pin"]
            try h.manager.replaceProfile(profile)
            if retry {
                let result = await ProfileApplication.$testInput.withValue(.unreadableBar(in: h.directory)) {
                    await h.manager.applyStartupProfile()
                    return await h.manager.layoutTask?.value
                }
                try #require(result?.retryPending == true)
                h.manager.connectedDisplaySet = { ProfileDisplaySet([laptop]) }
                #expect(!h.manager.applyCoordinator.retryAtReadableSettle())
                #expect(!h.manager.applyCoordinator.episodes.hasCondition(from: .display))
                if let notice = h.manager.applyCoordinator.notice { await h.manager.applyCoordinator.dismissNotice(for: notice.attemptID) }
            } else {
                var input = ProfileApplication.TestInput.admitting(backupsIn: h.directory)
                input.beforeBackup = { h.manager.connectedDisplaySet = { ProfileDisplaySet([laptop]) } }
                let result = await ProfileApplication.$testInput.withValue(input) {
                    await h.manager.applyStartupProfile()
                    return await h.manager.layoutTask?.value
                }
                #expect(result?.layout == .superseded)
                #expect(result?.settings == .untouched)
            }
            #expect(h.manager.activeProfileID == nil)
        }
    }
}
