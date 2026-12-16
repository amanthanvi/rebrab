//
//  ProfileSettingsBoundsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Profile settings bounds", .serialized, .scratchDefaults)
struct ProfileSettingsBoundsTests {
    enum Invalid: CaseIterable {
        case interval, temporary, hover, tooltip, refresh, strategy, divider, displayCount, displayKey

        func set(in profile: inout Profile) {
            switch self {
            case .interval: profile.generalSettings.rehideInterval = 3601
            case .temporary: profile.generalSettings.tempShowInterval = -1
            case .hover: profile.advancedSettings.showOnHoverDelay = 60.1
            case .tooltip: profile.advancedSettings.tooltipDelay = -0.1
            case .refresh: profile.advancedSettings.iconRefreshInterval = 3601
            case .strategy: profile.generalSettings.rehideStrategyRawValue = -1
            case .divider: profile.advancedSettings.sectionDividerStyle = Int.max
            case .displayCount:
                profile.displayConfigurations = Dictionary(uniqueKeysWithValues: (0 ... 512).map { ("display-\($0)", .defaultConfiguration) })
            case .displayKey:
                profile.displayConfigurations = [String(repeating: "é", count: 129): .defaultConfiguration]
            }
        }
    }

    @Test("A bad setting in the second entry refuses the entire import before saving anything", arguments: Invalid.allCases)
    func rejectsInvalid(_ invalid: Invalid) throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, folder in
            let existing = try #require(manager.profiles.first)
            let first = try manager.loadProfile(id: existing.id)
            var second = first
            invalid.set(in: &second)
            let data = try manager.encoder.encode(ProfileExportBundle(entries: [.init(profile: first), .init(profile: second)]))
            let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            #expect(throws: ProfileImportPolicy.ImportError.invalidSettings) { try manager.importProfile(fromContents: data) }
            #expect(throws: ProfileImportPolicy.ImportError.invalidSettings) { try ThawProfileImporter.makeImport(exportFile: data) }
            #expect(manager.profiles == [existing])
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == before)
        }
    }

    @Test("Nonfinite values fail even when constructed directly in memory", arguments: [Double.nan, .infinity, -.infinity])
    func nonfinite(_ value: Double) throws {
        let original = try JSONDecoder().decode(Profile.self, from: Data("{}".utf8))
        for key in [
            \Profile.generalSettings.rehideInterval, \Profile.generalSettings.tempShowInterval,
            \Profile.advancedSettings.showOnHoverDelay, \Profile.advancedSettings.tooltipDelay,
            \Profile.advancedSettings.iconRefreshInterval,
        ] {
            var profile = original
            profile[keyPath: key] = value
            #expect(!profile.hasValidSettings)
            #expect(throws: ProfileImportPolicy.ImportError.invalidSettings) {
                try ProfileImportPolicy.validate(.init(entries: [.init(profile: profile)]))
            }
        }
    }

    @Test("Legacy defaults and both endpoints of every persisted range still import")
    func boundaries() throws {
        try ProfileTestDirectory.withManager(seeding: []) { manager, _ in
            let legacy = Data(#"{"version":1,"entries":[{"profile":{"name":"Legacy"}}]}"#.utf8)
            #expect(try manager.importProfile(fromContents: legacy).added == 1)
            let id = try #require(manager.profiles.first?.id)
            var profile = try manager.loadProfile(id: id)
            profile.displayConfigurations = Dictionary(uniqueKeysWithValues: (0 ..< 511).map { ("display-\($0)", .defaultConfiguration) })
            profile.displayConfigurations[String(repeating: "é", count: 128)] = .defaultConfiguration
            for (interval, delay) in [(0.0, 0.0), (3600.0, 60.0)] {
                profile.generalSettings.rehideInterval = interval
                profile.generalSettings.tempShowInterval = interval
                profile.advancedSettings.showOnHoverDelay = delay
                profile.advancedSettings.tooltipDelay = delay
                profile.advancedSettings.iconRefreshInterval = interval
                let data = try manager.encoder.encode(ProfileExportBundle(entries: [.init(profile: profile)]))
                #expect(try manager.importProfile(fromContents: data).added == 1)
            }
        }
    }

    @Test("An invalid snapshot stops before its first preference change")
    func invalidSnapshotsDoNotPartlyApply() {
        let world = LayoutEditorWorld()
        let settings = world.appState.settings
        var general = GeneralSettingsSnapshot.capture(from: settings)
        let originalHover = general.showOnHover
        general.showOnHover.toggle()
        general.tempShowInterval = .nan
        general.apply(to: settings)
        #expect(settings.visibility.showOnHover == originalHover)
        #expect(settings.visibility.tempShowInterval.isFinite)

        var advanced = AdvancedSettingsSnapshot.capture(from: settings)
        let originalSection = advanced.enableAlwaysHiddenSection
        advanced.enableAlwaysHiddenSection.toggle()
        advanced.sectionDividerStyle = -1
        advanced.apply(to: settings)
        #expect(settings.layout.enableAlwaysHiddenSection == originalSection)
    }

    @Test("An invalid profile already on disk leaves the healthy settings, backup and active profile alone")
    func refusesStoredProfile() async throws {
        let folder = try ProfileTestDirectory.make(seeding: ["Work", "Old"])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        let world = LayoutEditorWorld()
        let state = world.appState
        let active = manager.profiles[0].id
        manager.activeProfileID = active
        let id = manager.profiles[1].id
        var old = try manager.loadProfile(id: id)
        let interval = state.settings.visibility.rehideInterval
        let hover = state.settings.visibility.showOnHover
        old.generalSettings.rehideInterval = 3601
        old.generalSettings.showOnHover = !hover
        try manager.replaceProfile(old)
        try SettingsBackupContent(state.settings).validate()
        let result = try await manager.switchToProfile(id: id, on: state, relaunchesApps: false, confirms: false, origin: .manual(.profilesPage)).value
        #expect(result.layout == .refused(.invalidSettings) && result.settings == .untouched)
        #expect(result.notice == ProfileImportPolicy.ImportError.invalidSettings.errorDescription)
        #expect(manager.activeProfileID == active && result.backupURL == nil)
        #expect(state.settings.visibility.rehideInterval == interval)
        #expect(state.settings.visibility.showOnHover == hover)
        try SettingsBackupContent(state.settings).validate()
        await manager.applyCoordinator.dismissNotice(for: result.attemptID)
    }
}
