//
//  ProfileNotchMetadataTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Profile notch metadata", .serialized, .scratchDefaults)
struct ProfileNotchMetadataTests {
    private static let notch = NotchProfilePart(suite: ["NotchHoverDelay": .number(0.7)], modules: [:])

    @Test("Saving, duplicating and importing keep the notch part and its manifest flag")
    func writesNotchMetadata() throws {
        try ProfileTestDirectory.withManager(seeding: []) { manager, tmp in
            var content = Bartender7ProfileTemplate.defaultBase
            content.notch = Self.notch
            let original = try manager.saveProfile(name: "Original", content: content)
            manager.setLayoutBehavior(keepsChanges: false, reappliesAtLaunch: true, forProfileID: original)
            try manager.duplicateProfile(id: original, newName: "Duplicate")
            let export = tmp.appending(path: "export.json")
            try manager.exportProfile(id: original, to: export)
            try manager.importProfile(from: export)

            let manifest = try manager.encoder.encode(manager.profiles)
            #expect(try Data(contentsOf: manager.manifestURL) == manifest)
            #expect(manager.profiles.count == 3)
            for entry in manager.profiles {
                #expect(entry.includesNotch == true)
                #expect(entry.keepsLayoutChanges == false)
                #expect(entry.reappliesAtLaunch)
                #expect(try manager.loadProfile(id: entry.id).notch == Self.notch)
            }
        }
    }

    @Test("Legacy missing and false notch flags recover once while keeping other fields", arguments: [false, true])
    func recoversLegacyNotchMetadata(explicitFalse: Bool) throws {
        try ProfileTestDirectory.withManager(seeding: ["Old", "No notch"]) { manager, tmp in
            let entry = manager.profiles[0]
            let second = manager.profiles[1]
            var profile = try manager.loadProfile(id: entry.id)
            profile.notch = Self.notch
            try manager.encoder.encode(profile).write(to: manager.profileURL(for: entry.id))
            manager.setAssociatedSpace(key: "Fixture", forProfileID: entry.id)
            manager.profiles[0].includesNotch = explicitFalse ? false : nil
            try manager.saveManifest()
            let original = try Data(contentsOf: manager.manifestURL)
            var rows = try #require(try JSONSerialization.jsonObject(with: original) as? [[String: Any]])
            rows[0]["futureField"] = 73
            try JSONSerialization.data(withJSONObject: rows).write(to: manager.manifestURL)

            manager.recoverLegacyNotchMetadata()

            let reloaded = ProfileManager(profilesDirectory: tmp)
            #expect(reloaded.profiles[0].includesNotch == true)
            #expect(reloaded.profiles[0].associatedSpaceKey == "Fixture")
            #expect(reloaded.profiles[0].modifiedAt == entry.modifiedAt)
            #expect(reloaded.profiles[1].includesNotch == false)
            let repaired = try Data(contentsOf: manager.manifestURL)
            let recoveredRows = try #require(try JSONSerialization.jsonObject(with: repaired) as? [[String: Any]])
            #expect(recoveredRows[0]["futureField"] as? Int == 73)

            // An already inspected false flag stops recovery from opening the profile file on every launch.
            var other = try manager.loadProfile(id: second.id)
            other.notch = Self.notch
            try manager.encoder.encode(other).write(to: manager.profileURL(for: other.id))
            reloaded.recoverLegacyNotchMetadata()
            #expect(reloaded.profiles[1].includesNotch == false)
            #expect(try Data(contentsOf: manager.manifestURL) == repaired)
        }
    }
}
