//
//  ActivateMenuBarItemIntentTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import Testing
@testable import Thaw

/// Verifies ActivateMenuBarItemIntent awaits activation and maps every outcome cleanly.
@MainActor
@Suite("Open Menu Bar Item intent outcomes", .serialized, .scratchDefaults)
struct ActivateMenuBarItemIntentTests {
    @Test("performActivation awaits and maps all MenuBarItemActivationOutcome cases without IntentDeputy")
    func activateMenuBarItemIntentAwaitsAndMapsAllOutcomes() async throws {
        // Both completed(true) and completed(false) succeed after awaiting.
        var awaitedCount = 0
        for observed in [true, false] {
            try await ActivateMenuBarItemIntent.performActivation(identifier: "com.example.a:Item") { id in
                #expect(id == "com.example.a:Item")
                await Task.yield()
                awaitedCount += 1
                return .completed(reactionObserved: observed)
            }
        }
        #expect(awaitedCount == 2)

        let refusals: [(MenuBarItemActivationOutcome, ThawIntentError)] = [
            (.permissionMissing, .accessibilityOff),
            (.itemUnavailable, .itemUnavailable),
            (.identityUnverified, .itemIdentityUnverified),
            (.activationFailed, .itemActivationFailed),
            (.zenModeOn, .zenModeIsOn),
        ]
        for (outcome, error) in refusals {
            await #expect(throws: error) {
                try await ActivateMenuBarItemIntent.performActivation(identifier: "id") { _ in outcome }
            }
        }
    }
}
