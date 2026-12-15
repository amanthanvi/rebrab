//
//  ListMenuBarProfilesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import Foundation
import Testing
@testable import Thaw

/// List Menu Bar Profiles (SET-021, T9): the manifest's profiles in its order, with `isActive` decided in one place, so a
/// resolved entity and the list agree. The manifest is in a throwaway directory, and the app state is a test's own.
@MainActor
@Suite("List Menu Bar Profiles", .serialized, .scratchDefaults)
struct ListMenuBarProfilesTests {
    /// The query over a manifest of names, with the app state's active profile set to the one at activeIndex, or to an ID no
    /// manifest entry has when activeIndex is -1.
    private func withProfiles(
        _ names: [String], activeIndex: Int?, _ body: (ProfileEntityQuery, [ProfileMetadata]) async throws -> Void
    ) async throws {
        let directory = try ProfileTestDirectory.make(seeding: names)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = ProfileManager(profilesDirectory: directory).profiles
        let appState = AppState()
        appState.profileManager.activeProfileID = activeIndex.map { $0 < 0 ? UUID() : profiles[$0].id }
        let previous = IntentAppState.provider
        IntentAppState.provider = { appState }
        defer { IntentAppState.provider = previous }
        try await body(ProfileEntityQuery(manifestURL: directory.appendingPathComponent("profiles.json")), profiles)
    }

    @Test("The list keeps the manifest's order and marks the active profile, and a resolved entity says the same (T9)")
    func activeAgrees() async throws {
        try await withProfiles(["Work", "Home", "Travel"], activeIndex: 1) { query, profiles in
            let listed = await query.allProfiles()
            #expect(listed.map(\.name) == ["Work", "Home", "Travel"])
            #expect(listed.map(\.id) == profiles.map(\.id.uuidString))
            #expect(listed.map(\.isActive) == [false, true, false])
            let resolved = try await query.entities(for: [profiles[1].id.uuidString, profiles[0].id.uuidString])
            #expect(resolved.map(\.isActive) == [false, true], "in the manifest's order, the same flags")
            let suggested = try await query.suggestedEntities()
            #expect(suggested.map(\.isActive) == [false, true, false])
        }
    }

    /// Review of #396, finding 6: the action itself, not only the query it shares.
    @Test("The action returns the manifest's profiles in order with the active one marked (T9)")
    func performLists() async throws {
        try await withProfiles(["Work", "Home", "Travel"], activeIndex: 2) { query, profiles in
            let result = try await ListMenuBarProfilesIntent.$queryForTesting.withValue(query) {
                try await ListMenuBarProfilesIntent().perform()
            }
            let returned = try #require(result.value, "the result carries the list")
            #expect(returned.map(\.id) == profiles.map(\.id.uuidString))
            #expect(returned.map(\.isActive) == [false, false, true])
        }
    }

    @Test("An active ID no manifest entry has marks nothing active, as list-profiles says (T9)")
    func staleActiveID() async throws {
        try await withProfiles(["Work", "Home"], activeIndex: -1) { query, profiles in
            let listed = await query.allProfiles()
            #expect(listed.map(\.isActive) == [false, false])
            let launcher = LauncherURIPayload.ProfileList(profiles: profiles, activeProfileID: UUID())
            #expect(launcher.activeProfileId == nil)
        }
    }

    @Test("Without the app, every profile is listed and none is active (T9)")
    func noApp() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["Work", "Home"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let previous = IntentAppState.provider
        IntentAppState.provider = { nil }
        defer { IntentAppState.provider = previous }
        let listed = await ProfileEntityQuery(manifestURL: directory.appendingPathComponent("profiles.json")).allProfiles()
        #expect(listed.map(\.name) == ["Work", "Home"])
        let anyActive = listed.contains { $0.isActive }
        #expect(!anyActive)
    }

    @Test("The profile entity stores its id, name and active flag")
    func entityShape() {
        let labels = Set(Mirror(reflecting: ProfileEntity(id: "a", name: "A")).children.compactMap(\.label))
        #expect(labels == ["id", "_name", "_isActive"])
    }
}
