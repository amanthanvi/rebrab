//
//  ActivateMenuBarItemIntentTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import Foundation
import Testing
@testable import Thaw

/// Verifies ActivateMenuBarItemIntent awaits activation, maps every outcome cleanly,
/// and stays outside IntentDeputy per ADR 0017 (wringer 04#1.7, Carbon 1).
@MainActor
@Suite("Open Menu Bar Item intent outcomes", .serialized, .scratchDefaults)
struct ActivateMenuBarItemIntentTests {
    @Test("performActivation awaits and maps all MenuBarItemActivationOutcome cases without IntentDeputy")
    func activateMenuBarItemIntentAwaitsAndMapsAllOutcomes() async throws {
        // 1. Both completed(true) and completed(false) succeed after awaiting.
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

        // 2. permissionMissing -> ThawIntentError.accessibilityOff.
        await #expect(throws: ThawIntentError.accessibilityOff) {
            try await ActivateMenuBarItemIntent.performActivation(identifier: "id") { _ in
                .permissionMissing
            }
        }

        // 3. itemUnavailable -> ThawIntentError.itemUnavailable.
        await #expect(throws: ThawIntentError.itemUnavailable) {
            try await ActivateMenuBarItemIntent.performActivation(identifier: "id") { _ in
                .itemUnavailable
            }
        }

        // 4. identityUnverified -> ThawIntentError.itemIdentityUnverified.
        await #expect(throws: ThawIntentError.itemIdentityUnverified) {
            try await ActivateMenuBarItemIntent.performActivation(identifier: "id") { _ in
                .identityUnverified
            }
        }

        // 5. activationFailed -> ThawIntentError.itemActivationFailed.
        await #expect(throws: ThawIntentError.itemActivationFailed) {
            try await ActivateMenuBarItemIntent.performActivation(identifier: "id") { _ in
                .activationFailed
            }
        }
    }

    @Test("ActivateMenuBarItemIntent stays outside IntentDeputy per ADR 0017")
    func activateIntentDoesNotCallIntentDeputy() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("Thaw/App/Intents/ActivateMenuBarItemIntent.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        #expect(!source.contains("IntentDeputy.admit"))
        #expect(source.contains("await appState.itemManager.activateItem("))
    }
}
