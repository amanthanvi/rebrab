//
//  IceImporterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// An Ice setup arrives as one Rebrab profile laid over the person's current settings.
@MainActor
@Suite("Ice import")
struct IceImporterTests {
    private static func profile(_ result: MenuBarAppImport) throws -> Profile {
        try #require(result.bundle.entries.first?.profile)
    }

    @Test("Reveal, rehide and always hidden settings carry over")
    func settings() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        base.globalDisplayConfiguration = .defaultBeforeBar
        let saved = DisplayThawBarConfiguration.defaultBeforeBar.withGridColumns(8)
        base.displayConfigurations = ["Fixture": saved]
        let result = try IceImporter.makeImport(domain: ImportFixtures.iceDomain(), base: base)
        let profile = try Self.profile(result)
        #expect(result.source == .ice)
        #expect(profile.name == "Ice")
        #expect(profile.generalSettings.showOnHover)
        #expect(profile.generalSettings.showOnScroll)
        #expect(!profile.generalSettings.showOnClick)
        #expect(profile.generalSettings.autoRehide)
        #expect(profile.generalSettings.rehideStrategyRawValue == RehideStrategy.timed.rawValue)
        #expect(profile.generalSettings.rehideInterval == 12)
        #expect(profile.generalSettings.useThawBar)
        #expect(profile.generalSettings.thawBarLocation == .mousePointer)
        #expect(profile.globalDisplayConfiguration == base.globalDisplayConfiguration.withUseThawBar(true).withThawBarLocation(.mousePointer))
        #expect(profile.displayConfigurations["Fixture"] == saved.withUseThawBar(true).withThawBarLocation(.mousePointer))
        #expect(profile.advancedSettings.enableAlwaysHiddenSection)
        #expect(!profile.advancedSettings.hideApplicationMenus)
        #expect(!profile.advancedSettings.enableSecondaryContextMenu)
        #expect(profile.advancedSettings.sectionDividerStyle == SectionDividerStyle.chevron.rawValue)
        #expect(profile.generalSettings.tempShowInterval == 20)
        #expect(profile.advancedSettings.showOnHoverDelay == 0.7)
        #expect(result.report.outcome(for: "ShowOnHover")?.isImported == true)
        #expect(result.report.outcome(for: "ShowContextMenuOnRightClick")?.isImported == true)
        #expect(result.report.outcome(for: "ShowSectionDividers")?.isImported == true)
        #expect(!result.setsLayout)
    }

    @Test("Imported settings go over the current setup, and what Ice lacks is left alone")
    func laidOverTheBase() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        base.generalSettings.showOnClick = true
        base.advancedSettings.tooltipDelay = 3
        base.hotkeys = ["ToggleAutoRehide": ImportFixtures.shortcut]
        base.globalDisplayConfiguration = .defaultConfiguration.withUseThawBar(true).withThawBarLocation(.leftAligned)
        base.displayConfigurations = ["Fixture": .defaultConfiguration.withThawBarLocation(.mousePointer)]
        let profile = try Self.profile(IceImporter.makeImport(domain: ["ShowOnHover": true], base: base))
        #expect(profile.generalSettings.showOnHover)
        #expect(profile.generalSettings.showOnClick)
        #expect(profile.advancedSettings.tooltipDelay == 3)
        #expect(profile.hotkeys["ToggleAutoRehide"] == ImportFixtures.shortcut)
        #expect(profile.globalDisplayConfiguration == base.globalDisplayConfiguration)
        #expect(profile.displayConfigurations == base.displayConfigurations)
    }

    @Test("Shortcuts for Rebrab's actions carry over and the rest are reported")
    func shortcuts() throws {
        let result = try IceImporter.makeImport(domain: ImportFixtures.iceDomain())
        #expect(try Self.profile(result).hotkeys["ToggleHiddenSection"] == ImportFixtures.shortcut)
        #expect(try Self.profile(result).hotkeys["NotAnAction"] == nil)
        #expect(result.report.outcome(for: "ToggleHiddenSection")?.isImported == true)
        #expect(result.report.outcome(for: "NotAnAction") == .notImported(reason: Bartender7ImportReason.shortcutNotRecognized))
        #expect(!Bartender7ImportReason.shortcutNotRecognized.localized.key.contains("Bartender"))
    }

    @Test("Section dividers off becomes no divider, and Thaw's renamed keys are not read as Ice's")
    func dividersAndRenamedKeys() throws {
        let off = try Self.profile(IceImporter.makeImport(domain: ["ShowSectionDividers": false]))
        #expect(off.advancedSettings.sectionDividerStyle == SectionDividerStyle.noDivider.rawValue)
        // Ice 0.11 never wrote these; Thaw did, so a file holding them is reported rather than trusted.
        let result = try IceImporter.makeImport(domain: ["ShowOnHover": true, "EnableSecondaryContextMenu": false, "SectionDividerStyle": 3, "TooltipDelay": 9.0])
        for key in ["EnableSecondaryContextMenu", "SectionDividerStyle", "TooltipDelay"] {
            #expect(result.report.outcome(for: key)?.isImported == false, "\(key)")
        }
        let profile = try Self.profile(result)
        #expect(profile.advancedSettings.sectionDividerStyle == AdvancedSettingsSnapshot.defaults.sectionDividerStyle)
        #expect(profile.advancedSettings.tooltipDelay == AdvancedSettingsSnapshot.defaults.tooltipDelay)
    }

    @Test("Item spacing, the layout and unknown keys are reported, never copied")
    func notImported() throws {
        let result = try IceImporter.makeImport(domain: ImportFixtures.iceDomain())
        #expect(result.report.outcome(for: "ItemSpacingOffset")?.isImported == false)
        #expect(result.report.outcome(for: "menu bar layout")?.isImported == false)
        #expect(result.report.outcome(for: "FutureBlob") == .notImported(reason: Bartender7ImportReason.notRecognized))
        #expect(result.report.outcome(for: "IceBarPinnedLocation")?.isImported == false)
        #expect(result.report.outcome(for: "hasMigrated0_11_10") == nil)
        #expect(!ImportFixtures.text(of: result.report).contains(ImportFixtures.secret))
        #expect(try result.exportData().range(of: Data(ImportFixtures.secret.utf8)) == nil)
    }

    @Test("Ice's appearance document is read with Rebrab's own decoder")
    func appearance() throws {
        var configuration = Defaults.DefaultValue.menuBarAppearanceConfigurationV2
        configuration.leftMargin = 11
        configuration.staticConfiguration.tintKind = .solid
        let data = try JSONEncoder().encode(configuration)
        let result = try IceImporter.makeImport(domain: ["ShowOnHover": true, "MenuBarAppearanceConfigurationV2": data])
        #expect(try Self.profile(result).appearanceConfiguration.leftMargin == 11)
        #expect(try Self.profile(result).appearanceConfiguration.staticConfiguration.tintKind == .solid)
        #expect(result.report.outcome(for: "menu bar appearance")?.isImported == true)

        let damaged = try IceImporter.makeImport(domain: ["ShowOnHover": true, "MenuBarAppearanceConfigurationV2": Data("nope".utf8)])
        #expect(damaged.report.outcome(for: "MenuBarAppearanceConfigurationV2")?.isImported == false)
    }

    @Test("A value of the wrong kind is reported and leaves the setting alone")
    func wrongKind() throws {
        let result = try IceImporter.makeImport(domain: ["ShowOnHover": "maybe", "RehideStrategy": 99, "IceBarLocation": 7])
        let profile = try Self.profile(result)
        #expect(profile.generalSettings.showOnHover == GeneralSettingsSnapshot.defaults.showOnHover)
        #expect(result.report.outcome(for: "ShowOnHover") == .notImported(reason: Bartender7ImportReason.unreadable))
        #expect(result.report.outcome(for: "RehideStrategy")?.isImported == false)
        #expect(result.report.outcome(for: "IceBarLocation")?.isImported == false)
    }

    @Test("A preferences file imports like its domain")
    func preferencesFile() throws {
        let result = try IceImporter.makeImport(preferencesFile: ImportFixtures.plist(["ShowOnHover": true, "RehideInterval": 9.0]))
        #expect(try Self.profile(result).generalSettings.rehideInterval == 9)
    }

    @Test("Bartender and unrelated settings are not Ice's")
    func notIce() {
        #expect(throws: MenuBarAppImportError.looksLike(.bartender6, picked: .ice)) {
            try IceImporter.makeImport(domain: ImportFixtures.bartender6Domain())
        }
        #expect(throws: MenuBarAppImportError.notThisApp(.ice)) { try IceImporter.makeImport(domain: ["Something": 1]) }
    }
}
