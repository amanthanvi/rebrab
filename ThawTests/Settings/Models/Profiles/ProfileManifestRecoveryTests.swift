//
//  ProfileManifestRecoveryTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawUI

@MainActor
@Suite("Profile manifest recovery", .serialized, .scratchDefaults)
struct ProfileManifestRecoveryTests {
    @Test("Rebuilding shortcuts with an unreadable manifest keeps the saved bindings")
    func unreadableManifestKeepsShortcuts() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { original, tmp in
            let id = try #require(original.profiles.first?.id)
            let combination = KeyCombination(key: .a, modifiers: [.command, .option, .control, .shift])
            let shortcuts = [id.uuidString: try JSONEncoder().encode(combination)]
            HotkeyBindingStore.profiles.setRawBindings(shortcuts)
            try Data("bad JSON".utf8).write(to: original.manifestURL)

            let manager = ProfileManager(profilesDirectory: tmp)
            let appState = AppState()
            manager.appState = appState
            manager.rebuildProfileHotkeys()

            #expect(manager.profiles.isEmpty)
            #expect(manager.profileHotkeys.isEmpty)
            #expect(HotkeyBindingStore.profiles.rawBindings() == shortcuts)
            withExtendedLifetime(appState) {}
        }
    }

    @Test("An unreadable manifest refuses edits before they create or delete profile files")
    func unreadableManifestRefusesWrites() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { original, tmp in
            let id = try #require(original.profiles.first?.id)
            let profile = try original.loadProfile(id: id)
            let exported = tmp.appending(path: "export.json")
            try original.exportProfile(id: id, to: exported)
            let malformedManifest = Data("bad JSON".utf8)
            try malformedManifest.write(to: original.manifestURL)
            let files = try Set(FileManager.default.contentsOfDirectory(atPath: tmp.path))

            let manager = ProfileManager(profilesDirectory: tmp)
            #expect(throws: (any Error).self) { try manager.saveProfile(name: "New", content: profile.content) }
            #expect(throws: (any Error).self) { try manager.importProfile(from: exported) }
            #expect(throws: (any Error).self) { try manager.importProfile(fromContents: Data(contentsOf: exported)) }
            #expect(throws: (any Error).self) { try manager.deleteProfile(id: id) }
            #expect(throws: (any Error).self) { try manager.saveManifest() }

            #expect(manager.profiles.isEmpty)
            #expect(try Data(contentsOf: original.manifestURL) == malformedManifest)
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: tmp.path)) == files)
        }
    }

    @Test("A dangling manifest link or existing profile files keep the location in recovery", arguments: [false, true])
    func incompleteManifestLocation(danglingLink: Bool) throws {
        try ProfileTestDirectory.withManager(seeding: danglingLink ? [] : ["Work"]) { original, tmp in
            let id = original.profiles.first?.id ?? UUID()
            let binding = try JSONEncoder().encode(KeyCombination(key: .a, modifiers: [.command, .option]))
            HotkeyBindingStore.profiles.setRawBindings([id.uuidString: binding])
            try FileManager.default.removeItem(at: original.manifestURL)
            let missing = tmp.appending(path: "unavailable.json")
            if danglingLink {
                try FileManager.default.createSymbolicLink(at: original.manifestURL, withDestinationURL: missing)
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: tmp.path).sorted()

            let manager = ProfileManager(profilesDirectory: tmp)
            let appState = AppState()
            manager.appState = appState
            manager.rebuildProfileHotkeys()
            #expect(throws: (any Error).self) { try manager.saveProfile(name: "New", content: Bartender7ProfileTemplate.defaultBase) }

            #expect(HotkeyBindingStore.profiles.rawBindings() == [id.uuidString: binding])
            #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.path).sorted() == names)
            if danglingLink {
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: original.manifestURL.path)
                #expect(target == missing.path)
            }
            withExtendedLifetime(appState) {}
        }
    }

    @Test("An unreadable manifest keeps the startup Focus session in defaults")
    func unreadableManifestKeepsStartupFocus() async throws {
        let tmp = try ProfileTestDirectory.make(seeding: ["Home", "Focus"])
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("bad JSON".utf8).write(to: tmp.appending(path: "profiles.json"))
        let record = FocusSessionStore.Record()
        let before = FocusProfileSession(applied: UUID(), restoreTo: UUID(), choiceAtStart: nil)
        record.session = before
        let manager = ProfileManager(profilesDirectory: tmp, focusSessionRecord: record)
        manager.focusSessions.load()
        manager.focusFilterSignal = FocusFilterSignal { nil }
        manager.place = { (nil, nil) }

        await manager.applyStartupProfile()
        #expect(record.session == before)
        #expect(manager.focusSessions.session == before)

        await manager.endFocusSession(atLaunch: false)
        #expect(record.session == before)
    }

}
