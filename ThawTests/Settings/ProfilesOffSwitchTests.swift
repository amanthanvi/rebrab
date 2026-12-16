//
//  ProfilesOffSwitchTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Profiles switched off must not switch on their own, whichever path asks.
@MainActor
@Suite("Automatic profile switches while Profiles is off", .scratchDefaults)
struct ProfilesOffSwitchTests {
    private func settledDisplayChange(profilesOn: Bool) async throws -> (active: UUID?, profile: UUID) {
        let tmp = try ProfileTestDirectory.make(seeding: ["Docked"])
        defer { try? FileManager.default.removeItem(at: tmp) }
        let appState = AppState()
        let manager = ProfileManager(profilesDirectory: tmp)
        manager.appState = appState
        let id = try #require(manager.profiles.first?.id)
        ProfilesFeature().isOn = profilesOn

        manager.place = { ("space", "dock") }
        manager.setAssociatedDisplay(uuid: "dock", forProfileID: id)
        DisplayProfileSwitch(displayUUID: "laptop").settle(displayUUID: "dock", activeSpaceKey: "space", on: manager)
        // The profile becomes active once its apply fully applies (PRF-019).
        _ = await manager.layoutTask?.value
        return (manager.activeProfileID, id)
    }

    @Test("A settled display change doesn't switch profiles while Profiles is off")
    func displayChangeWhileOff() async throws {
        #expect(try await settledDisplayChange(profilesOn: false).active == nil)
    }

    @Test("A settled display change switches profiles while Profiles is on")
    func displayChangeWhileOn() async throws {
        let result = try await settledDisplayChange(profilesOn: true)
        #expect(result.active == result.profile)
    }

    @Test("Disabling Profiles ends a pending display decision even if Profiles comes back before admission")
    func disabledDuringSwitch() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["Desk"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = ProfileManager(profilesDirectory: directory)
        let app = AppState()
        manager.appState = app
        let feature = ProfilesFeature()
        feature.onChange = { manager.profilesFeatureChanged() }
        feature.isOn = true
        manager.place = { ("space", "dock") }
        manager.setAssociatedDisplay(uuid: "dock", forProfileID: manager.profiles[0].id)
        DisplayProfileSwitch(displayUUID: "laptop").settle(displayUUID: "dock", activeSpaceKey: "space", on: manager)
        let task = try #require(manager.layoutTask)
        feature.isOn = false
        feature.isOn = true
        let result = await task.value
        #expect(result.layout == .superseded)
        #expect(result.settings == .untouched)
        #expect(manager.activeProfileID == nil)
        #expect(!manager.applyCoordinator.episodes.hasCondition(from: .display))
    }
}
