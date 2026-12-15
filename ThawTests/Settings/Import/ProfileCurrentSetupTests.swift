//
//  ProfileCurrentSetupTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The import sheet asks the app for the current setup, which an import lays another app's settings over.
@MainActor
@Suite("Current setup for imports", .serialized, .scratchDefaults, .barReadable)
struct ProfileCurrentSetupTests {
    @Test("The current setup action survives the link to the settings process")
    func actionRoundTrips() throws {
        let data = try JSONEncoder().encode(ProfilePageAction.currentSetup)
        guard case .currentSetup = try JSONDecoder().decode(ProfilePageAction.self, from: data) else {
            Issue.record("The action changed on the way")
            return
        }
    }

    @Test("The app answers with its settings as a profile and saves nothing")
    func answersWithAProfile() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "CurrentSetupTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = ProfileManager(profilesDirectory: directory)
        let performer = ProfilePagePerformer(profileManager: manager, appState: AppState())

        let done = try performer.perform(.currentSetup)

        let profile = try #require(done.outcome.currentSetup)
        #expect(profile.generalSettings.showOnClick == GeneralSettingsSnapshot.capture(from: performer.appState.settings).showOnClick)
        #expect(manager.profiles.isEmpty)
        #expect(done.undo == nil)
        let sent = try JSONEncoder().encode(done.outcome)
        #expect(try JSONDecoder().decode(ProfilePageOutcome.self, from: sent).currentSetup?.name == profile.name)
    }
}
