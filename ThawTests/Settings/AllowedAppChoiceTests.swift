//
//  AllowedAppChoiceTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Adding an allowed app comes from picking the app, not typing its bundle ID.
@Suite("Allowed app choice")
struct AllowedAppChoiceTests {
    @Test("A picked app with a bundle ID is added")
    func newAppIsAdded() {
        #expect(PrivacySettings.choice(forBundleID: "com.example.App", allowed: []) == .add("com.example.App"))
    }

    @Test("An app that is already allowed is not added twice")
    func allowedAppIsReported() {
        let choice = PrivacySettings.choice(forBundleID: "com.example.App", allowed: ["com.example.App"])
        #expect(choice == .alreadyAllowed("com.example.App"))
    }

    @Test("An app without a bundle ID can't be allowed")
    func missingBundleIDIsRefused() {
        #expect(PrivacySettings.choice(forBundleID: nil, allowed: []) == .noBundleID)
        #expect(PrivacySettings.choice(forBundleID: "  ", allowed: []) == .noBundleID)
    }

    @Test("Padded identifiers are refused without trimming")
    func paddedBundleIDIsRefused() {
        #expect(PrivacySettings.choice(forBundleID: " com.example.App\n", allowed: []) == .noBundleID)
        let choice = PrivacySettings.choice(forBundleID: "com.example.App ", allowed: ["com.example.App"])
        #expect(choice == .noBundleID)
    }

    @Test("Debug Add submits the current app through the approval edit path", .scratchDefaults)
    @MainActor
    func addCurrentAppUsesTheSameEdit() throws {
        let bundleID = try #require(Bundle.main.bundleIdentifier)
        let settings = PrivacySettings()
        let team = "TEAMA00001"
        var edits: [ApprovalsSettingsLink.Edit] = []
        settings.approvalEdits = PrivacyApprovalsCoordinator(isDetached: false, editInApp: { edit in
            edits.append(edit)
            return .committed(.init(rows: [], isEnabled: true))
        }, install: { _ in })

        settings.addCurrentApp { url in
            #expect(url == Bundle.main.bundleURL)
            return SettingsURISender(bundleIdentifier: bundleID, teamIdentifier: team, codeHash: nil)
        }
        #expect(edits == [.add(bundleID: bundleID, signingID: bundleID, pin: .team(team))])

        settings.addCurrentApp { _ in nil }
        #expect(edits.count == 1)
    }
}
