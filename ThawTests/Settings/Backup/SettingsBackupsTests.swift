//
//  SettingsBackupsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@Suite("Local settings recovery", .serialized, .scratchDefaults)
@MainActor
struct SettingsBackupsTests {
    @Test("A backup from before the overflow switch was retired, and before the hover area, still restores")
    func olderBackup() throws {
        try withStore { _, settings in
            settings.visibility.rehideInterval = 42
            settings.visibility.hoverArea = .menuBar
            var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(SettingsBackupContent(settings))) as? [String: Any])
            var switches = try #require(fields["switches"] as? [String: Any])
            switches[MigrationManager.overflowBarKey] = true
            fields["switches"] = switches
            fields["hoverArea"] = nil
            settings.visibility.rehideInterval = 12
            let older = try JSONDecoder().decode(SettingsBackupContent.self, from: JSONSerialization.data(withJSONObject: fields))
            try older.apply(to: settings)
            #expect(settings.visibility.rehideInterval == 42)
            #expect(settings.visibility.hoverArea == .menuBar)
        }
    }

    @Test("A prior snapshot restores preferences, preserves access choices and saves what it replaced")
    func restore() throws {
        try withStore { store, settings in
            settings.visibility.showOnClick = false
            settings.visibility.zenKeepsControls = true
            settings.thawBar.showAppIconsInThawBar = true
            settings.thawBar.guardMovingItemClicks = true
            settings.visibility.hoverArea = .menuBar
            settings.layout.requireOptionForSpacerEdit = true
            settings.thawBar.temporaryItemPlacement = .left
            settings.general.settingsAppearance = .dark
            settings.displaySettings.wideDisplayRule.minimumWidth = 2048
            Defaults.set(Data("private-grant".utf8), forKey: .profileSync)
            Defaults.set(true, forKey: .settingsURIEnabled)
            Defaults.set(["private-app"], forKey: .settingsURIWhitelist)
            let first = try store.save(.manual)
            let data = try Data(contentsOf: file(first, in: store))
            let text = try #require(String(bytes: data, encoding: .utf8))
            #expect(!text.contains("private-app"))
            #expect(!text.contains(Defaults.Key.profileSync.rawValue))
            #expect(!text.contains(Defaults.Key.settingsURIEnabled.rawValue))

            Defaults.removeObject(forKey: .profileSync)
            Defaults.removeObject(forKey: .settingsURIWhitelist)
            Defaults.set(false, forKey: .settingsURIEnabled)
            settings.visibility.showOnClick = true
            settings.visibility.zenKeepsControls = false
            settings.thawBar.showAppIconsInThawBar = false
            settings.thawBar.guardMovingItemClicks = false
            settings.visibility.hoverArea = .icon
            settings.layout.requireOptionForSpacerEdit = false
            settings.thawBar.temporaryItemPlacement = .original
            settings.general.settingsAppearance = .light
            settings.displaySettings.wideDisplayRule.minimumWidth = 3072

            let entries = try store.perform(.restore(first))
            #expect(!settings.visibility.showOnClick)
            #expect(settings.visibility.zenKeepsControls)
            #expect(settings.thawBar.showAppIconsInThawBar)
            #expect(settings.thawBar.guardMovingItemClicks)
            #expect(settings.visibility.hoverArea == .menuBar)
            #expect(settings.layout.requireOptionForSpacerEdit)
            #expect(settings.thawBar.temporaryItemPlacement == .left)
            #expect(settings.general.settingsAppearance == .dark)
            #expect(settings.displaySettings.wideDisplayRule.minimumWidth == 2048)
            #expect(Defaults.object(forKey: .profileSync) == nil)
            #expect(Defaults.object(forKey: .settingsURIWhitelist) == nil)
            #expect(!Defaults.bool(forKey: .settingsURIEnabled))
            let previous = try #require(entries.first)
            #expect(previous.reason == .beforeRestore)
            _ = try store.perform(.restore(previous))
            #expect(settings.visibility.showOnClick)
            #expect(settings.general.settingsAppearance == .light)
        }
    }

    @Test("The ten newest verified backups survive, and unrelated and damaged files stay untouched")
    func retention() throws {
        try withStore { store, _ in
            let unrelated = store.directory.appending(path: "settings-invalid.json")
            try Data([1, 2]).write(to: unrelated)
            let saved = try (0 ..< LayoutBackups.keep + 3).map { _ in try store.save(.manual) }
            let kept = try store.perform(.list)
            #expect(kept == Array(saved.suffix(LayoutBackups.keep).reversed()))
            #expect(!FileManager.default.fileExists(atPath: file(saved[0], in: store).path))
            #expect(try Data(contentsOf: unrelated) == Data([1, 2]))
        }
    }

    @Test("A replacement, corrupt file or symlink cannot be restored using a stale selection")
    func invalidRestore() throws {
        try withStore { store, settings in
            settings.visibility.autoRehide = false
            let saved = try store.save(.manual)
            let target = file(saved, in: store)
            settings.visibility.autoRehide = true
            let other = try store.save(.manual)
            try Data(contentsOf: file(other, in: store)).write(to: target)
            #expect(throws: SettingsBackups.Failure.self) { try store.perform(.restore(saved)) }
            try FileManager.default.removeItem(at: target)
            try FileManager.default.createSymbolicLink(at: target, withDestinationURL: file(other, in: store))
            #expect(throws: SettingsBackups.Failure.self) { try store.perform(.restore(saved)) }
            #expect(settings.visibility.autoRehide)
            #expect(try store.list() == [other])
        }
    }

    @Test("Reset makes a verified preimage and refuses if it cannot do so")
    func resetCheckpoint() throws {
        try withStore { store, settings in
            let original = !Defaults.DefaultValue.showOnHover
            settings.visibility.showOnHover = original
            let zoom = Defaults.store
            try SettingsBackups.$directoryOverride.withValue(store.directory) {
                try settings.resetAllSettingsToDefaults(zoomDefaults: zoom)
            }
            #expect(settings.visibility.showOnHover == Defaults.DefaultValue.showOnHover)
            let snapshot = try #require(store.list().first)
            #expect(snapshot.reason == .beforeReset)
            _ = try store.perform(.restore(snapshot))
            #expect(settings.visibility.showOnHover == original)
            let blocker = store.directory.appending(path: "not-a-folder")
            try Data().write(to: blocker)
            SettingsBackups.$directoryOverride.withValue(blocker) {
                #expect(throws: SettingsBackups.Failure.self) { try settings.resetAllSettingsToDefaults(zoomDefaults: zoom) }
            }
            #expect(settings.visibility.showOnHover == original)
        }
    }

    @Test("Only a validated import can add a settings checkpoint")
    func importCheckpoint() throws {
        try withStore { store, _ in
            let profiles = try ProfileTestDirectory.make(seeding: ["Desk"])
            defer { try? FileManager.default.removeItem(at: profiles) }
            try ProfileManager.$directoryOverride.withValue(profiles) {
                let app = AppState()
                let manager = app.profileManager
                manager.appState = app
                app.settings.visibility.rehideInterval = 3601
                let id = try #require(manager.profiles.first?.id)
                let bundle = try ProfileExportBundle(entries: [ProfileExportEntry(profile: manager.loadProfile(id: id))])
                try SettingsBackups.$directoryOverride.withValue(store.directory) {
                    #expect(throws: (any Error).self) { try manager.importProfile(fromContents: Data([0])) }
                    #expect(try store.list().isEmpty)
                    try LayoutBackups.$asked.withValue(LayoutBackups.BackupRequests()) {
                        _ = try manager.importProfile(fromContents: manager.encoder.encode(bundle))
                    }
                    #expect(try store.list().map(\.reason) == [.beforeImport])
                    #expect(app.settings.visibility.rehideInterval == 3601)
                }
            }
        }
    }

    private func file(_ entry: SettingsBackups.Entry, in store: SettingsBackups) -> URL {
        store.directory.appending(path: "settings-\(entry.id.uuidString).json")
    }

    private func withStore(_ body: (SettingsBackups, AppSettings) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = AppSettings()
        try body(SettingsBackups(settings: settings, directory: directory), settings)
    }
}

extension SettingsBackupsTests {
    @Test("A reset repairs invalid live timing only in its preimage and preserves valid preferences")
    func recoverInvalidValues() throws {
        try withStore { store, settings in
            let original = !Defaults.DefaultValue.showOnHover
            settings.visibility.showOnHover = original
            settings.visibility.rehideInterval = 3601
            settings.visibility.showOnHoverDelay = -1
            settings.visibility.tooltipDelay = 2
            settings.layout.iconRefreshInterval = 4000
            settings.layout.menuBarOrderFulfillmentTimeout = 301
            settings.appearance.screenCornerRadius = 513
            settings.displaySettings.wideDisplayRule.minimumWidth = 100_001
            #expect(throws: SettingsBackups.Failure.invalidSettings) { try store.save(.manual) }
            #expect(try store.list().isEmpty)
            try SettingsBackups.$directoryOverride.withValue(store.directory) {
                try settings.resetAllSettingsToDefaults(zoomDefaults: Defaults.store)
            }
            let checkpoint = try #require(store.list().first)
            #expect(checkpoint.reason == .beforeReset)
            #expect(settings.visibility.showOnHover == Defaults.DefaultValue.showOnHover)
            _ = try store.perform(.restore(checkpoint))
            #expect(settings.visibility.showOnHover == original)
            #expect(settings.visibility.rehideInterval == Defaults.DefaultValue.rehideInterval)
            #expect(settings.visibility.showOnHoverDelay == Defaults.DefaultValue.showOnHoverDelay)
            #expect(settings.visibility.tooltipDelay == 2)
            #expect(settings.layout.iconRefreshInterval == Defaults.DefaultValue.iconRefreshInterval)
            #expect(settings.layout.menuBarOrderFulfillmentTimeout == Defaults.DefaultValue.menuBarOrderFulfillmentTimeout)
            #expect(settings.appearance.screenCornerRadius == Defaults.DefaultValue.screenCornerRadius)
            #expect(settings.displaySettings.wideDisplayRule.minimumWidth == Defaults.DefaultValue.wideDisplayMinimumWidth)
        }
    }

    @Test("A good backup restores over invalid timing while out-of-range backup data remains inadmissible")
    func restoreOverInvalidValues() throws {
        try withStore { store, settings in
            settings.visibility.rehideInterval = 22
            let good = try store.save(.manual)
            settings.visibility.rehideInterval = 3601
            settings.visibility.tempShowInterval = .infinity
            let invalid = SettingsBackupContent(settings)
            #expect(throws: SettingsBackups.Failure.unreadable) { try invalid.apply(to: settings) }
            let latest = try #require(store.perform(.restore(good)).first)
            #expect(latest.reason == .beforeRestore)
            #expect(settings.visibility.rehideInterval == 22)
            _ = try store.perform(.restore(latest))
            #expect(settings.visibility.rehideInterval == Defaults.DefaultValue.rehideInterval)
            #expect(settings.visibility.tempShowInterval == Defaults.DefaultValue.tempShowInterval)
        }
    }
}

extension SettingsBackupsTests {
    @Test("Reset and undo restore the exact shared look and per-Space map, including disconnected Spaces and legacy IDs")
    func spaceLooks() throws {
        try withStore { detached, _ in
            let app = AppState()
            app.settings.performSetup(with: app)
            let manager = app.appearanceManager
            let store = SettingsBackups(settings: app.settings, directory: detached.directory)
            var shared = manager.configuration
            shared.leftMargin = 8
            var custom = shared
            custom.leftMargin = 16
            var legacy = shared
            legacy.leftMargin = 24
            let original = ["disconnected": custom, "7": legacy]
            manager.adopt(configuration: shared, spaceOverrides: original)
            let saved = try store.save(.beforeReset)
            app.settings.resetAppearance()
            #expect(manager.spaceOverrides.isEmpty)
            let undo = try #require(store.perform(.restore(saved)).first)
            #expect(manager.configuration == shared)
            #expect(manager.spaceOverrides == original)
            manager.mirrorActiveSpace(id: 7, key: "disconnected")
            #expect(manager.effectiveConfiguration == custom)
            manager.mirrorActiveSpace(id: 7, key: "unlisted")
            #expect(manager.effectiveConfiguration == legacy)
            let relaunched = MenuBarAppearanceManager()
            AppearanceSettingsLink.readSavedLook(into: relaunched)
            #expect(relaunched.configuration == shared)
            #expect(relaunched.spaceOverrides == original)
            manager.saveOverrideForActiveSpace()
            _ = try store.perform(.restore(undo))
            #expect(manager.configuration == Defaults.DefaultValue.menuBarAppearanceConfigurationV2)
            #expect(manager.spaceOverrides.isEmpty)
            AppearanceSettingsLink.readSavedLook(into: relaunched)
            #expect(relaunched.spaceOverrides.isEmpty)
        }
    }

    @Test("A legacy snapshot leaves later choices and Space looks alone. Invalid Space data restores nothing")
    func legacyAndMalformed() throws {
        let app = AppState()
        let settings = app.settings
        settings.performSetup(with: app)
        let manager = app.appearanceManager
        settings.visibility.zenKeepsControls = false
        settings.visibility.showOnHover = false
        let data = try JSONEncoder().encode(SettingsBackupContent(settings))
        var payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload["spaceOverrides"] = nil
        var switches = try #require(payload["switches"] as? [String: Bool])
        switches[Defaults.Key.zenKeepsControls.rawValue] = nil
        payload["switches"] = switches
        manager.mirrorActiveSpace(id: 1, key: "later")
        manager.saveOverrideForActiveSpace()
        settings.visibility.zenKeepsControls = true
        try restore(payload, to: settings)
        #expect(settings.visibility.zenKeepsControls)
        #expect(manager.spaceOverrides["later"] != nil)
        settings.visibility.showOnHover = true
        let look = try #require(payload["appearance"])
        for key in ["", "  ", "line\nbreak", String(repeating: "x", count: 257)] {
            payload["spaceOverrides"] = [key: look]
            #expect(throws: SettingsBackups.Failure.unreadable) { try restore(payload, to: settings) }
        }
        payload["spaceOverrides"] = ["later": "invalid"]
        #expect(throws: DecodingError.self) { try restore(payload, to: settings) }
        #expect(manager.spaceOverrides["later"] != nil)
        #expect(settings.visibility.showOnHover)
    }

    private func restore(_ object: [String: Any], to settings: AppSettings) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try JSONDecoder().decode(SettingsBackupContent.self, from: data).apply(to: settings)
    }
}
