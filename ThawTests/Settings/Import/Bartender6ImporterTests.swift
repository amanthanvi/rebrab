//
//  Bartender6ImporterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A Bartender 6 setup arrives as Rebrab profiles, and what can't come along is named with a reason.
@MainActor
@Suite("Bartender 6 import")
struct Bartender6ImporterTests {
    private static func canonical(_ identifier: String) -> String {
        ImportFixtures.canonical(identifier)
    }

    private static func makeImport(_ domain: [String: Any] = ImportFixtures.bartender6Domain()) throws -> MenuBarAppImport {
        try Bartender6Importer.makeImport(domain: domain, environment: ImportFixtures.environment)
    }

    @Test("Each preset becomes a profile, with the one in use first and selected")
    func presetsBecomeProfiles() throws {
        let result = try Self.makeImport()
        #expect(result.source == .bartender6)
        #expect(result.bundle.entries.map(\.profile.name) == ["Work", "Travel"])
        #expect(result.selectedProfileIndex == 0)
    }

    @Test("Show, Hide and AlwaysHide become the shown, hidden and always hidden sections in order")
    func sectionsCarryOver() throws {
        let layout = try #require(Self.makeImport().bundle.entries.first?.profile.menuBarLayout)
        #expect(layout.itemOrder?["visible"] == [Self.canonical("com.example.visible:Item-0")])
        #expect(layout.itemOrder?["hidden"] == [
            Self.canonical("com.example.hidden:Item-0"),
            Self.canonical("com.example.hidden:Item-1"),
        ])
        #expect(layout.itemOrder?["alwaysHidden"] == [Self.canonical("com.example.quiet:Item-0")])
        let travel = try #require(Self.makeImport().bundle.entries.last?.profile.menuBarLayout)
        #expect(travel.itemOrder?["visible"] == [Self.canonical("com.example.hidden:Item-0")])
    }

    @Test("Always Hidden is switched on when a preset uses it")
    func alwaysHiddenSwitchesOn() throws {
        let profile = try #require(Self.makeImport().bundle.entries.first?.profile)
        #expect(profile.advancedSettings.enableAlwaysHiddenSection)
    }

    @Test("Behavior settings Rebrab has are imported and the rest are reported with reasons")
    func settings() throws {
        let result = try Self.makeImport()
        let profile = try #require(result.bundle.entries.first?.profile)
        #expect(profile.generalSettings.showOnHover)
        #expect(profile.advancedSettings.showAllSectionsOnUserDrag)
        #expect(!profile.generalSettings.useThawBar)
        #expect(result.report.outcome(for: "MouseOverMenuBarTogglesBartender")?.isImported == true)
        #expect(result.report.outcome(for: "MouseExitDelay")?.isImported == false)
    }

    @Test("Unknown keys are named, and no value of theirs is repeated")
    func valuesStayOut() throws {
        let result = try Self.makeImport()
        #expect(result.report.outcome(for: "LicenseKey")?.isImported == false)
        #expect(result.report.outcome(for: "FutureRootBlob")?.isImported == false)
        #expect(!ImportFixtures.text(of: result.report).contains(ImportFixtures.secret))
        #expect(try result.exportData().range(of: Data(ImportFixtures.secret.utf8)) == nil)
    }

    @Test("A preferences file imports like the domain it was copied from")
    func preferencesFile() throws {
        let fromFile = try Bartender6Importer.makeImport(
            preferencesFile: ImportFixtures.plist(ImportFixtures.bartender6Domain()),
            environment: ImportFixtures.environment
        )
        #expect(fromFile.bundle.entries.map(\.profile.name) == ["Work", "Travel"])
    }

    @Test("Bartender 7 settings are turned away with a pointer to Bartender 7")
    func bartender7IsRefused() {
        var domain = ImportFixtures.bartender6Domain()
        domain["GoldenGateProfileSchemaVersion"] = 1
        #expect(throws: MenuBarAppImportError.looksLike(.bartender7, picked: .bartender6)) {
            try Self.makeImport(domain)
        }
    }

    @Test("Settings with no preset, and other apps' settings, are not Bartender 6's")
    func notBartender6() {
        #expect(throws: MenuBarAppImportError.notThisApp(.bartender6)) { try Self.makeImport(["ShowOnHover": true]) }
        #expect(throws: MenuBarAppImportError.notThisApp(.bartender6)) { try Self.makeImport(["ProfileSettings": [String: Any]()]) }
        #expect(throws: MenuBarAppImportError.unreadable) {
            try Bartender6Importer.makeImport(preferencesFile: Data("not a plist".utf8))
        }
    }

    @Test("More presets than one import may hold are refused")
    func tooManyPresets() {
        var settings = [String: Any]()
        for index in 0 ... ProfileImportPolicy.maxEntries + 1 {
            settings["p\(index)"] = ["name": "P\(index)", "Show": ["com.example.visible-Item-0"]]
        }
        #expect(throws: ProfileImportPolicy.ImportError.self) {
            try Self.makeImport(["ProfileSettings": settings])
        }
    }
}
