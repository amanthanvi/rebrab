//
//  PerDisplayThawBarMigrationTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The one-time move from the global Thaw Bar switches to a configuration per display, against a scratch store.
@MainActor
@Suite("Per-display Rebrab Bar migration", .scratchDefaults)
struct PerDisplayThawBarMigrationTests {
    private func storedConfigurations() throws -> [String: DisplayThawBarConfiguration]? {
        try Defaults.data(forKey: .displayThawBarConfigurations).map {
            try JSONDecoder().decode([String: DisplayThawBarConfiguration].self, from: $0)
        }
    }

    private func isSuccess(_ result: MigrationManager.MigrationResult) -> Bool {
        if case .success = result { true } else { false }
    }

    @Test("A Rebrab Bar that was off is marked migrated and gets no configurations")
    func disabledThawBarWritesNothing() throws {
        Defaults.set(false, forKey: .useThawBar)

        #expect(isSuccess(MigrationManager().migratePerDisplayThawBar()))

        #expect(Defaults.bool(forKey: .hasMigratedPerDisplayThawBar))
        #expect(try storedConfigurations() == nil)
    }

    @Test("A Rebrab Bar that was on gets one configuration per display with the old location")
    func enabledThawBarIsCarriedOver() throws {
        Defaults.set(true, forKey: .useThawBar)
        Defaults.set(false, forKey: .useThawBarOnlyOnNotchedDisplay)
        Defaults.set(ThawBarLocation.leftAligned.rawValue, forKey: .thawBarLocation)

        #expect(isSuccess(MigrationManager().migratePerDisplayThawBar()))

        #expect(Defaults.bool(forKey: .hasMigratedPerDisplayThawBar))
        let configurations = try #require(try storedConfigurations())
        #expect(configurations == DisplayThawBarConfiguration.buildConfigurations(onlyOnNotched: false, location: .leftAligned))
        #expect(configurations.values.allSatisfy { $0.useThawBar && $0.thawBarLocation == .leftAligned })
    }

    @Test("The display manager sees migrated settings before it seeds newly found displays")
    func setupKeepsLateMigration() throws {
        let appState = AppState()
        let manager = appState.settings.displaySettings
        let migrated = DisplayThawBarConfiguration.defaultConfiguration.withUseThawBar(true).withThawBarLocation(.leftAligned)
        let migratedID = "Migrated display"
        let newID = "New display"
        #expect(manager.configurations.isEmpty)

        // Migration writes after AppState has already loaded its display settings.
        let data = try JSONEncoder().encode([migratedID: migrated])
        Defaults.set(data, forKey: .displayThawBarConfigurations)
        manager.connectedScreens = {
            [
                .init(uuid: migratedID, name: migratedID, hasNotch: true),
                .init(uuid: newID, name: newID, hasNotch: false),
            ]
        }
        manager.performSetup(with: appState)

        #expect(manager.configuration(forUUID: migratedID) == migrated)
        #expect(manager.configurations[newID] == .defaultBeforeBar, "an install with displays but no template predates the Bar default")
        #expect(try storedConfigurations() == manager.configurations)
    }

    @Test("Legacy migration adds missing entries and keeps existing per-display choices")
    func migrationPreservesOverrides() throws {
        let current = DisplayThawBarConfiguration.buildConfigurations(onlyOnNotched: false, location: .leftAligned)
        let id = try #require(current.keys.sorted().first)
        let saved = DisplayThawBarConfiguration.defaultConfiguration.withItemSpacingOffset(6).withGridColumns(7)
        let data = try JSONEncoder().encode([id: saved])
        Defaults.set(data, forKey: .displayThawBarConfigurations)
        Defaults.set(true, forKey: .useThawBar)
        Defaults.set(ThawBarLocation.leftAligned.rawValue, forKey: .thawBarLocation)

        #expect(isSuccess(MigrationManager().migratePerDisplayThawBar()))

        #expect(try storedConfigurations() == current.merging([id: saved]) { _, saved in saved })
    }

    @Test("A stored location this version doesn't know becomes the dynamic location")
    func unknownLocationIsDynamic() throws {
        Defaults.set(true, forKey: .useThawBar)
        Defaults.set(true, forKey: .useThawBarOnlyOnNotchedDisplay)
        Defaults.set(99, forKey: .thawBarLocation)

        _ = MigrationManager().migratePerDisplayThawBar()

        let configurations = try #require(try storedConfigurations())
        #expect(configurations == DisplayThawBarConfiguration.buildConfigurations(onlyOnNotched: true, location: .dynamic))
    }

    @Test("Once migrated, later changes to the old switches are left alone")
    func migrationRunsOnce() throws {
        Defaults.set(true, forKey: .hasMigratedPerDisplayThawBar)
        Defaults.set(true, forKey: .useThawBar)

        #expect(isSuccess(MigrationManager().migratePerDisplayThawBar()))

        #expect(try storedConfigurations() == nil)
    }

    @Test("A failed migration names the step and the underlying error")
    func failureDescription() {
        let error = MigrationManager.MigrationError.perDisplayThawBarMigrationError(CocoaError(.coderInvalidValue))
        #expect(error.description.hasPrefix("Error migrating per-display Rebrab Bar configuration: "))
        #expect(error.description.contains("NSCocoaErrorDomain"))
    }
}
