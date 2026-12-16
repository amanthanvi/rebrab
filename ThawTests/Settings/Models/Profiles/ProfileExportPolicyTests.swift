//
//  ProfileExportPolicyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Profile export and preview", .serialized, .scratchDefaults)
struct ProfileExportPolicyTests {
    @Test("Export All respects the importer count limit while a single profile remains exportable")
    func countLimit() throws {
        let maximum = ProfileImportPolicy.maxEntries
        try ProfileTestDirectory.withManager(seeding: (0 ..< maximum).map { "Desk \($0)" }) { manager, _ in
            let performer = ProfilePagePerformer(profileManager: manager, appState: LayoutEditorWorld().appState)
            let contents = try #require(performer.perform(.export(id: nil)).outcome.exported)
            let bundle = try manager.decoder.decode(ProfileExportBundle.self, from: contents)
            #expect(bundle.entries.count == maximum)
            try ProfileImportPolicy.validate(bundle)
            let last = try manager.saveProfile(name: "Extra", content: bundle.entries[0].profile.content)
            #expect(throws: ProfileImportPolicy.ImportError.tooManyProfiles(maximum + 1)) { try performer.perform(.export(id: nil)) }
            #expect(manager.exportAllProfiles().json == nil)
            let single = try #require(performer.perform(.export(id: last)).outcome.exported)
            #expect(try manager.importProfile(fromContents: single).added == 1)
        }
    }

    @Test("An export with too many local spacers refuses before overwriting an existing destination")
    func spacerLimit() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, folder in
            let id = try #require(manager.profiles.first?.id)
            var profile = try manager.loadProfile(id: id)
            profile.menuBarLayout.spacers = (0 ... MenuBarSpacer.importLimit).map { _ in MenuBarSpacer() }
            try manager.replaceProfile(profile)
            let destination = folder.appending(path: "previous.json")
            let previous = Data("Existing export".utf8)
            try previous.write(to: destination)
            #expect(throws: ProfileImportPolicy.ImportError.invalidSpacers) { try manager.exportProfile(id: id, to: destination) }
            #expect(throws: ProfileImportPolicy.ImportError.invalidSpacers) { try manager.exportContents(id: nil) }
            #expect(try Data(contentsOf: destination) == previous)
            profile.menuBarLayout.spacers?.removeLast()
            try manager.replaceProfile(profile)
            let data = try manager.exportContents(id: nil).data
            #expect(try manager.importProfile(fromContents: data).added == 1)
        }
    }

    @Test("Export checks actual encoded bytes and accepts exactly the file limit")
    func encodedSize() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, _ in
            let id = try #require(manager.profiles.first?.id)
            var profile = try manager.loadProfile(id: id)
            profile.menuBarLayout.customNames = ["com.example.item:Item": ""]
            try manager.replaceProfile(profile)
            let overhead = try manager.exportContents(id: nil).data.count
            let padding = String(repeating: "x", count: ProfileImportPolicy.maxBytes - overhead)
            profile.menuBarLayout.customNames["com.example.item:Item"] = padding
            try manager.replaceProfile(profile)
            #expect(try manager.exportContents(id: nil).data.count == ProfileImportPolicy.maxBytes)
            profile.menuBarLayout.customNames["com.example.item:Item"] = padding + "x"
            try manager.replaceProfile(profile)
            #expect(throws: ProfileImportPolicy.ImportError.tooLarge) { try manager.exportContents(id: nil) }
            #expect(throws: ProfileImportPolicy.ImportError.tooLarge) { try manager.exportContents(id: id) }
        }
    }

    @Test("A replacement with the same ID and timestamp invalidates the selected preview across the Settings link")
    func previewAfterReplacement() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, folder in
            let mirror = ProfileManager(profilesDirectory: folder)
            let id = try #require(manager.profiles.first?.id)
            var profile = try manager.loadProfile(id: id)
            try manager.replaceProfile(profile)
            mirror.mirror(manager.profiles)
            let previous = ProfileSettingsPane.PreviewRequest(profile: mirror.profiles.first, revision: 0)
            profile.generalSettings.showOnHover.toggle()
            try manager.replaceProfile(profile)
            let payload = try #require(SettingsLinkPayload.encode(manager.profiles))
            let next = try #require(SettingsLinkPayload.decode([ProfileMetadata].self, from: payload))
            mirror.mirror(next)
            let current = ProfileSettingsPane.PreviewRequest(profile: mirror.profiles.first, revision: 0)
            #expect(previous.profile?.id == current.profile?.id)
            #expect(previous.profile?.modifiedAt == current.profile?.modifiedAt)
            #expect(previous != current)
            #expect(try mirror.loadProfile(id: id).generalSettings.showOnHover == profile.generalSettings.showOnHover)
        }
    }
}
