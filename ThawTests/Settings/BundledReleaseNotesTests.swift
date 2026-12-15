//
//  BundledReleaseNotesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Bundled release notes", .scratchDefaults)
struct BundledReleaseNotesTests {
    @Test("The product ships its own matching notes even when the saved fetch preference is on")
    func installedVersion() throws {
        Defaults.set(true, forKey: .fetchReleaseNotes)
        let notes = try #require(BundledReleaseNotes.installed)
        #expect(notes.version == Constants.versionString)
        #expect(notes.facts?.contains("Build \(Constants.buildString)") == true)
        #expect(!notes.intro.isEmpty)
        #expect(!notes.sections.isEmpty)
        #expect(notes.sections.allSatisfy { $0.themes.contains { !$0.bullets.isEmpty } })
        #expect(Constants.repositoryURL.absoluteString == "https://github.com/amanthanvi/rebrab-macos")
        #expect(Constants.releasesURL.absoluteString == "https://github.com/amanthanvi/rebrab-macos/releases")
    }

    @Test("An older or missing version never picks another release, the cache, or a network URL")
    func matchingOnly() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "## [Unreleased]\nNext year\n## [1.1.0]\nNew\n## [1.0.0]\nOld\n## [0.9.0]\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(BundledReleaseNotes.load(from: file, version: "1.0.0")?.version == "1.0.0")
        #expect(BundledReleaseNotes.load(from: file, version: "0.9.0") == nil)
        #expect(BundledReleaseNotes.load(from: file, version: "0.1.0") == nil)
        #expect(BundledReleaseNotes.load(from: nil, version: "1.0.0") == nil)
        #expect(BundledReleaseNotes.load(from: Constants.releasesURL, version: "1.0.0") == nil)
    }

    @Test("The app bundle declares neither an update feed nor a remote changelog")
    func noNetworkReleaseMetadata() {
        let keys = ["SUFeedURL", "SUEnableAutomaticChecks", "SUShowReleaseNotes", "SUPublicEDKey", "ThawChangelogURL"]
        for key in keys {
            #expect(Bundle.main.object(forInfoDictionaryKey: key) == nil)
        }
    }
}
