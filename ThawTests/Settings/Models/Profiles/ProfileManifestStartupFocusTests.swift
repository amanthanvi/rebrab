//
//  ProfileManifestStartupFocusTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawUI

/// Startup with an unreadable profile manifest leaves the saved Focus session and the active profile alone on the paths
/// that don't end in endFocusSession: a Focus filter that names a saved profile, and Profiles switched off.
@MainActor
@Suite("Startup Focus with an unreadable profile manifest", .serialized, .scratchDefaults)
struct ProfileManifestStartupFocusTests {
    /// Counts the Space and display lookups and the Focus announcements a startup makes.
    private final class PlaceLookups {
        var count = 0
        var announced = 0
    }

    private struct Fixture {
        let directory: URL
        let manager: ProfileManager
        let record: FocusSessionStore.Record
        let before: FocusProfileSession
        let requested: UUID
        let lookups: PlaceLookups
    }

    /// Two readable profile files under an unreadable manifest, and a saved session from a Focus that applied neither.
    private func makeFixture(filterNamesProfile: Bool) throws -> Fixture {
        let directory = try ProfileTestDirectory.make(seeding: ["Home", "Focus"])
        let requested = try #require(ProfileManager(profilesDirectory: directory).profiles.first { $0.name == "Focus" }?.id)
        try Data("bad JSON".utf8).write(to: directory.appending(path: "profiles.json"))
        let record = FocusSessionStore.Record()
        let before = FocusProfileSession(applied: UUID(), restoreTo: UUID(), choiceAtStart: nil)
        record.session = before
        let manager = ProfileManager(profilesDirectory: directory, focusSessionRecord: record)
        manager.focusSessions.load()
        manager.focusFilterSignal = FocusFilterSignal { filterNamesProfile ? requested.uuidString : nil }
        let lookups = PlaceLookups()
        manager.place = {
            lookups.count += 1
            return ("Fixture Space", "Fixture Display")
        }
        manager.announceFocusAtLaunch = { lookups.announced += 1 }
        return Fixture(directory: directory, manager: manager, record: record, before: before, requested: requested, lookups: lookups)
    }

    private func expectUntouched(_ fixture: Fixture) {
        #expect(fixture.record.session == fixture.before)
        #expect(fixture.manager.focusSessions.session == fixture.before)
        #expect(fixture.manager.activeProfileID == nil)
        #expect(!fixture.manager.focusFilterActive)
        #expect(fixture.lookups.count == 0, "no Space or display profile was looked up")
        #expect(fixture.lookups.announced == 0, "no Focus was announced")
        #expect(fixture.manager.lastActiveSpaceKey == nil)
    }

    @Test("A Focus filter naming a readable saved profile applies nothing while the manifest is unreadable")
    func filterNamesReadableProfile() async throws {
        ProfilesFeature().isOn = true
        let fixture = try makeFixture(filterNamesProfile: true)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        #expect(try fixture.manager.loadProfile(id: fixture.requested).name == "Focus", "the named profile's own file is readable")
        let appState = AppState()
        fixture.manager.appState = appState

        await fixture.manager.applyStartupProfile()

        expectUntouched(fixture)
        withExtendedLifetime(appState) {}
    }

    @Test("Profiles switched off keeps the saved Focus session while the manifest is unreadable")
    func profilesOffKeepsSession() async throws {
        ProfilesFeature().isOn = false
        let fixture = try makeFixture(filterNamesProfile: false)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        await fixture.manager.applyStartupProfile()

        expectUntouched(fixture)
    }
}
