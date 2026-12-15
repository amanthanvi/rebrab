//
//  LauncherProfileEpisodeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

extension SettingsURIResponseSuites {
    /// apply-profile from a trigger (PRF-019): the episode counts only from Rebrab's own Triggers module that passes the
    /// signature check, threaded through #424's action path, and each layout verdict maps to its outcome.
    @MainActor
    @Suite("Launcher URI: a trigger's profile episode")
    struct LauncherProfileEpisodeTests {
        private let callback = "callback=floe://thaw-response"

        private func module(_ identifier: ModuleIdentifier) throws -> SettingsURISender {
            let host = try #require(Bundle.main.bundleIdentifier)
            return SettingsURISender(
                bundleIdentifier: host + ModuleLaunchEnvironment.moduleBundleSeparator + identifier.rawValue, teamIdentifier: "TEAM", codeHash: nil
            )
        }

        @Test("A trusted Triggers module applies as its episode, and its retry answers the same request later")
        func trustedTriggersAppliesAsItsEpisode() async throws {
            let fake = FakeLauncherEnvironment()
            let profile = fake.addProfile(named: "Work")
            fake.trustsSender = { _ in true }
            let episode = UUID()
            let url = "rebrab://apply-profile?profile-id=\(profile.uuidString)&profile-episode=\(episode.uuidString)&\(callback)&requestId=r1"
            let capture = try await fake.send(url, sender: module(.triggers))

            guard case let .automatic(key)? = fake.appliedOrigins.first else {
                Issue.record("expected a trigger's automatic apply, got \(fake.appliedOrigins)")
                return
            }
            #expect(key.source == .trigger && key.conditionGeneration == episode && key.profileID == profile)
            #expect(fake.retryCallbacks == [true])
            let data = try #require(capture.callbackResponse()["data"] as? [String: Any])
            #expect(data["profileEpisode"] as? String == episode.uuidString)

            let retry = try #require(fake.retryReplies.first)
            let later = URIDeliveryCapture()
            let result = ProfileApplyResult(
                attemptID: UUID(), profileID: profile, origin: .automatic(key), settings: .applied(notchWarnings: []),
                layout: .applied(limits: []), backupURL: nil
            )
            await later.run { retry(result) }
            let second = try later.callbackResponse()
            #expect(second["requestId"] as? String == "r1")
            #expect((second["data"] as? [String: Any])?["outcome"] as? String == "applied")
        }

        @Test("An untrusted Triggers module, or any other sender, applies as a manual request with no retry", arguments: [
            (ModuleIdentifier.triggers, false), (.widgets, true),
        ])
        func otherSendersApplyManually(identifier: ModuleIdentifier, trusted: Bool) async throws {
            let fake = FakeLauncherEnvironment()
            let profile = fake.addProfile(named: "Work")
            fake.trustsSender = { _ in trusted }
            let url = "rebrab://apply-profile?profile-id=\(profile.uuidString)&profile-episode=\(UUID().uuidString)&\(callback)"
            let capture = try await fake.send(url, sender: module(identifier))

            #expect(fake.appliedOrigins == [.manual(.uri)])
            #expect(fake.retryCallbacks == [false])
            let data = try #require(capture.callbackResponse()["data"] as? [String: Any])
            #expect(data["profileEpisode"] == nil)
        }

        @Test("Settings that needed no arrangement report applied; an unverified arrangement says so", arguments: [
            (ProfileApplyResult.LayoutVerdict.notRequested, "applied"), (.unverified(limits: []), "layoutUnverified"),
        ])
        func verdictMapsToItsOutcome(verdict: ProfileApplyResult.LayoutVerdict, outcome: String) async throws {
            let fake = FakeLauncherEnvironment()
            let profile = fake.addProfile(named: "Work")
            fake.layoutVerdict = verdict
            let capture = try await fake.send("rebrab://apply-profile?profile-id=\(profile.uuidString)&\(callback)")
            let data = try #require(capture.callbackResponse()["data"] as? [String: Any])
            #expect(data["outcome"] as? String == outcome)
        }
    }
}
