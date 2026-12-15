//
//  PrivacyPinTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Privacy's approved apps say how each approval is pinned, and mark a row that names an app the approval isn't pinned
/// to (#159): a program running as the user can write an entry under another app's identifier, and the row would show
/// that app's name and icon.
@MainActor
@Suite("Privacy approved apps: pins", .scratchDefaults)
struct PrivacyPinTests {
    private static let team = "TEAMA00001"

    private func sender(_ name: String, team: String? = nil, hash: String? = nil) -> SettingsURISender {
        SettingsURISender(bundleIdentifier: name, teamIdentifier: team, codeHash: hash)
    }

    /// The model with these approvals, each row checked against the installed apps given (absent: not installed).
    private func model(installed: [String: SettingsURISender?]) async -> PrivacySettings {
        let settings = PrivacySettings()
        settings.installedLookup = PrivacySettings.InstalledLookup(
            locate: { installed.keys.contains($0) ? URL(fileURLWithPath: "/Applications/\($0).app") : nil },
            identify: { url in installed[url.deletingPathExtension().lastPathComponent] ?? nil }
        )
        // A new check, with the stand-in; the one the model started as it was made is dropped.
        settings.refreshWhitelist()
        await settings.installedCheck?.value
        return settings
    }

    private func row(_ settings: PrivacySettings, _ bundleId: String) throws -> PrivacySettings.WhitelistedApp {
        try #require(settings.whitelistedApps.first { $0.bundleId == bundleId })
    }

    @Test("A row says how its approval is pinned: a team, this build only, or nothing")
    func pinText() throws {
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.team", teamIdentifier: Self.team)
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.hash", codeHash: "aa")
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.none")
        let settings = PrivacySettings()
        #expect(try row(settings, "com.example.team").pin == .team(Self.team))
        #expect(try row(settings, "com.example.hash").pin == .codeHash("aa"))
        #expect(try row(settings, "com.example.none").pin == .none)
        #expect(PrivacySettings.RowNote.pin(.team(Self.team)).text == "Signed by team \(Self.team)")
        #expect(PrivacySettings.RowNote.pin(.codeHash("aa")).text == "This build only (code hash)")
        #expect(PrivacySettings.RowNote.pin(.none).text == "Not tied to a program, so it never matches")
        let written = PrivacySettings.RowNote.pin(.team("TEAM\n\u{202E}Signed by Apple and more")).text
        #expect(!written.contains("\n") && !written.unicodeScalars.contains("\u{202E}"), "a written team is cleaned")
        #expect(written.count <= "Signed by team ".count + 21, "and capped at 20, with an ellipsis")
    }

    @Test("A row whose installed app is another program is marked; the program it is pinned to, or no app, is not")
    func mismatchIsMarked() async throws {
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.forged", codeHash: "ff")
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.same", teamIdentifier: Self.team)
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.gone", codeHash: "aa")
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.unsigned", teamIdentifier: Self.team)
        let settings = await model(installed: [
            "com.example.forged": sender("com.example.forged", team: "TEAMB00002"),
            "com.example.same": sender("com.example.same", team: Self.team),
            "com.example.unsigned": nil,
        ])
        let forged = try row(settings, "com.example.forged")
        #expect(forged.installed == .differs)
        #expect(PrivacySettings.notes(for: forged) == [PrivacySettings.RowNote.pin(.codeHash("ff")), .differs])
        #expect(PrivacySettings.RowNote.differs.isWarning && PrivacySettings.RowNote.differs.text == "Not the app installed with this identifier")
        #expect(try row(settings, "com.example.same").installed == .matches)
        #expect(PrivacySettings.notes(for: try row(settings, "com.example.same")) == [PrivacySettings.RowNote.pin(.team(Self.team))])
        #expect(try row(settings, "com.example.gone").installed == .notInstalled)
        #expect(PrivacySettings.notes(for: try row(settings, "com.example.gone")) == [PrivacySettings.RowNote.pin(.codeHash("aa")), .notInstalled])
        #expect(try row(settings, "com.example.unsigned").installed == .differs, "an app with no valid signature matches no pin")
    }

    @Test("The row's check is the one a request gets: differsFromGrant agrees with isPinMismatch for a listed sender")
    func sameLogicAsTheRequest() {
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.agree", teamIdentifier: Self.team)
        for who in [sender("com.example.agree", team: Self.team), sender("com.example.agree", team: "TEAMB00002"), sender("com.example.agree", hash: "aa")] {
            #expect(SettingsURIHandler.differsFromGrant(who, bundleId: "com.example.agree") == SettingsURIHandler.isPinMismatch(sender: who))
        }
        #expect(!SettingsURIHandler.differsFromGrant(sender("com.example.agree", team: Self.team), bundleId: "com.example.agree"))
    }
}
