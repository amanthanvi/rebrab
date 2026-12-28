//
//  SaneBarImporterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// A SaneBar export arrives as one Rebrab profile, and what can't come along is named with a reason.
@MainActor
@Suite("SaneBar import")
struct SaneBarImporterTests {
    private static let wifi = "\(SharedConstants.menuBarHostingBundleID):com.apple.menuextra.wifi"

    private static func profile(_ result: MenuBarAppImport) throws -> Profile {
        try #require(result.bundle.entries.first?.profile)
    }

    @Test("Reveal and rehide behavior carry over")
    func settings() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        base.globalDisplayConfiguration = .defaultBeforeBar
        let saved = DisplayThawBarConfiguration.defaultBeforeBar.withThawBarLocation(.leftAligned)
        base.displayConfigurations = ["Fixture": saved]
        let result = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport(), base: base)
        let profile = try Self.profile(result)
        #expect(result.source == .saneBar)
        #expect(profile.name == "SaneBar")
        #expect(profile.generalSettings.showOnHover)
        #expect(!profile.generalSettings.showOnScroll)
        #expect(profile.generalSettings.showOnClick)
        #expect(profile.generalSettings.autoRehide)
        #expect(profile.generalSettings.rehideStrategyRawValue == RehideStrategy.timed.rawValue)
        #expect(profile.generalSettings.rehideInterval == 7)
        #expect(profile.generalSettings.useThawBar)
        #expect(profile.globalDisplayConfiguration.useThawBar)
        #expect(profile.displayConfigurations["Fixture"] == saved.withUseThawBar(true))
        #expect(!profile.generalSettings.showThawIcon)
        #expect(result.report.outcome(for: "hideMainIcon")?.isImported == true)
        #expect(profile.advancedSettings.showOnHoverDelay == 0.4)
        #expect(!profile.advancedSettings.hideApplicationMenus)
        #expect(profile.advancedSettings.showAllSectionsOnUserDrag)
        #expect(profile.advancedSettings.enableAlwaysHiddenSection)
    }

    @Test("Rehiding when the focused app changes takes over from the timer")
    func rehideOnAppChange() throws {
        let export = ImportFixtures.json(["version": 2, "settings": ["autoRehide": true, "rehideDelay": 5, "rehideOnAppChange": true]])
        let profile = try Self.profile(SaneBarImporter.makeImport(exportFile: export))
        #expect(profile.generalSettings.rehideStrategyRawValue == RehideStrategy.focusedApp.rawValue)
    }

    @Test("Hide all other items keeps the listed items shown and moves the rest of the layout to Hidden")
    func hideAllOthers() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        let known = ImportFixtures.canonical("com.example.hidden:Known")
        let old = ImportFixtures.canonical("com.example.quiet:Old")
        let item = ImportFixtures.canonical("com.example.visible:Item")
        base.menuBarLayout.itemOrder = ["visible": [known, item], "hidden": [old]]
        let result = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport(), base: base)
        let layout = try Self.profile(result).menuBarLayout
        #expect(layout.itemOrder?["visible"] == [item, ImportFixtures.canonical(Self.wifi)])
        #expect(layout.itemOrder?["hidden"] == [known, old])
        #expect(layout.itemOrder?["alwaysHidden"] == [ImportFixtures.canonical("com.example.quiet:Pinned")])
        #expect(layout.itemSectionMap?[known] == "hidden")
        #expect(layout.newItemsPlacement?.sectionKey == "hidden")
        #expect(result.report.outcome(for: "com.example.visible::axid:Item")?.isImported == true)
        #expect(result.report.outcome(for: "com.apple.menuextra.wifi")?.isImported == true)
    }

    @Test("A pinned visible item is reported once with its final section and original name")
    func pinnedTakesPrecedence() throws {
        let key = "com.example.visible::axid:Item"
        let export = ImportFixtures.json(["version": 2, "settings": [
            "hideAllOtherMenuBarItems": true,
            "hideAllOtherVisibleItemIds": [key],
            "alwaysHiddenPinnedItemIds": [key],
        ]])
        let result = try SaneBarImporter.makeImport(exportFile: export)
        let layout = try Self.profile(result).menuBarLayout
        let identifier = try #require(SaneBarImporter.identifier(for: key))
        #expect(layout.itemSectionMap?[identifier] == "alwaysHidden")
        let notes = result.report.entries(in: .layout).filter { $0.subject == key }.map(\.outcome)
        #expect(notes == [.imported(note: MenuBarSectionName.alwaysHidden.localized)])
    }

    @Test("Items of an app SaneBar names only by app or position stay where they are instead of moving to Hidden")
    func unresolvedAppsStay() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        let spareVisible = ImportFixtures.canonical("com.example.spare:Shown")
        let spareHidden = ImportFixtures.canonical("com.example.spare:Tucked")
        let spareAlways = ImportFixtures.canonical("com.example.spare:Deep")
        let other = ImportFixtures.canonical("com.example.hidden:Other")
        base.menuBarLayout.itemOrder = ["visible": [spareVisible, other], "hidden": [spareHidden], "alwaysHidden": [spareAlways]]
        let result = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport(), base: base)
        let layout = try Self.profile(result).menuBarLayout
        #expect(layout.itemOrder?["visible"]?.contains(spareVisible) == true)
        #expect(layout.itemOrder?["hidden"]?.contains(spareHidden) == true)
        #expect(layout.itemOrder?["alwaysHidden"]?.contains(spareAlways) == true)
        // An item of an app SaneBar did not list as visible still moves to Hidden.
        #expect(layout.itemOrder?["hidden"]?.contains(other) == true)
        #expect(layout.itemOrder?["visible"]?.contains(other) == false)
        #expect(layout.itemSectionMap?[spareVisible] == "visible")
    }

    @Test("An unresolved pinned entry also keeps its app's items in place when Hide all other items is on")
    func unresolvedPinnedStays() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        let pinnedApp = ImportFixtures.canonical("com.example.quiet:Shown")
        let other = ImportFixtures.canonical("com.example.hidden:Other")
        base.menuBarLayout.itemOrder = ["visible": [pinnedApp, other]]
        let export = ImportFixtures.json([
            "version": 2,
            "settings": [
                "hideAllOtherMenuBarItems": true,
                "hideAllOtherVisibleItemIds": ["com.example.visible::axid:Item"],
                "alwaysHiddenPinnedItemIds": ["com.example.quiet::statusItem:1"],
            ],
        ])
        let result = try SaneBarImporter.makeImport(exportFile: export, base: base)
        let layout = try Self.profile(result).menuBarLayout
        #expect(layout.itemOrder?["visible"]?.contains(pinnedApp) == true)
        #expect(layout.itemOrder?["hidden"]?.contains(pinnedApp) != true)
        #expect(layout.itemOrder?["hidden"]?.contains(other) == true)
        let reason = result.report.outcome(for: "com.example.quiet::statusItem:1")
        guard case let .notImported(text)? = reason else {
            Issue.record("The pinned entry should be reported")
            return
        }
        #expect(text.localized.key.contains("stay where Rebrab has them"))
    }

    @Test("An unresolved visible entry says its app's items are not moved to Hidden")
    func unresolvedVisibleReason() throws {
        let result = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        guard case let .notImported(text)? = result.report.outcome(for: "com.example.spare::statusItem:2") else {
            Issue.record("The entry should be reported")
            return
        }
        #expect(text.localized.key.contains("none of that app's items move to Hidden"))
    }

    @Test("Items SaneBar names only by app or position are reported, not guessed")
    func unnamedItems() throws {
        let result = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        #expect(result.report.outcome(for: "com.example.spare::statusItem:2")?.isImported == false)
        #expect(result.report.outcome(for: "com.example.spare")?.isImported == false)
    }

    @Test("A setup with no layout change says it set none")
    func setsLayoutOnlyWhenChanged() throws {
        let plain = ImportFixtures.json(["version": 2, "settings": ["showOnHover": true]])
        #expect(try !SaneBarImporter.makeImport(exportFile: plain).setsLayout)
        #expect(try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport()).setsLayout)
    }

    @Test("Unknown keys get a reason that doesn't name another app")
    func neutralReason() throws {
        let export = ImportFixtures.json(["version": 2, "settings": ["showOnHover": true, "futureThing": 1]])
        let result = try SaneBarImporter.makeImport(exportFile: export)
        #expect(result.report.outcome(for: "futureThing") == .notImported(reason: Bartender7ImportReason.notRecognized))
        #expect(!Bartender7ImportReason.notRecognized.localized.key.contains("Bartender"))
    }

    @Test("Pinned items go to Always Hidden even when Hide all other items is off")
    func pinnedWithoutHideAll() throws {
        let export = ImportFixtures.json([
            "version": 2,
            "settings": [
                "showOnHover": true, "hideAllOtherMenuBarItems": false,
                "hideAllOtherVisibleItemIds": ["com.example.visible::axid:Item"],
                "alwaysHiddenPinnedItemIds": ["com.example.quiet::axid:Pinned"],
            ],
        ])
        let result = try SaneBarImporter.makeImport(exportFile: export)
        let profile = try Self.profile(result)
        #expect(profile.menuBarLayout.itemOrder?["alwaysHidden"] == [ImportFixtures.canonical("com.example.quiet:Pinned")])
        #expect(profile.menuBarLayout.itemOrder?["visible"] == nil)
        #expect(profile.advancedSettings.enableAlwaysHiddenSection)
        #expect(profile.menuBarLayout.newItemsPlacement == nil)
        #expect(result.report.outcome(for: "hideAllOtherVisibleItemIds")?.isImported == false)
    }

    @Test("Light and dark tints, border, shadow and shape carry over while the appearance is on")
    func appearance() throws {
        let profile = try Self.profile(SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport()))
        let configuration = profile.appearanceConfiguration
        #expect(configuration.isDynamic)
        #expect(configuration.shapeKind == .full)
        let light = configuration.lightModeConfiguration
        #expect(light.tintKind == .solid)
        #expect(light.tintOpacity == 0.4)
        #expect(light.hasShadow)
        #expect(light.hasBorder)
        #expect(light.borderWidth == 2)
        let lightComponents = try #require(light.tintColor.components)
        #expect(abs(lightComponents[0] - 0x11 / 255.0) < 0.001)
        #expect(abs(lightComponents[2] - 0x33 / 255.0) < 0.001)
        #expect(configuration.darkModeConfiguration.tintOpacity == 0.6)
        let darkComponents = try #require(configuration.darkModeConfiguration.tintColor.components)
        #expect(abs(darkComponents[0] - 0xCC / 255.0) < 0.001)
    }

    @Test("Liquid Glass selects the glass tint, and an appearance that is off changes nothing")
    func glassAndOff() throws {
        let glass = ImportFixtures.json(["version": 1, "settings": ["menuBarAppearance": ["isEnabled": true, "useLiquidGlass": true], "autoRehide": false]])
        let glassProfile = try Self.profile(SaneBarImporter.makeImport(exportFile: glass))
        #expect(glassProfile.appearanceConfiguration.lightModeConfiguration.tintKind == .glass)

        let off = ImportFixtures.json(["version": 1, "settings": ["menuBarAppearance": ["isEnabled": false, "tintColor": "#112233"], "autoRehide": false]])
        let result = try SaneBarImporter.makeImport(exportFile: off)
        #expect(try Self.profile(result).appearanceConfiguration == Bartender7ProfileTemplate.defaultBase.appearanceConfiguration)
        #expect(result.report.outcome(for: "menuBarAppearance")?.isImported == false)
    }

    @Test("An older export that is the settings alone imports like an archive")
    func bareSettings() throws {
        let export = ImportFixtures.json(["showOnHover": true, "rehideDelay": 9, "autoRehide": true])
        let profile = try Self.profile(SaneBarImporter.makeImport(exportFile: export))
        #expect(profile.generalSettings.showOnHover)
        #expect(profile.generalSettings.rehideInterval == 9)
    }

    @Test("Spacing, spacers, triggers, saved profiles and security settings are reported without their values")
    func notImported() throws {
        let result = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        for key in [
            "menuBarSpacing", "layoutMode", "spacerCount", "showOnAppLaunch", "triggerApps", "requireAuthToShowHiddenIcons",
            "scriptTriggerPath", "savedProfiles", "layoutSnapshot",
        ] {
            #expect(result.report.outcome(for: key)?.isImported == false, "\(key) should be reported")
        }
        #expect(result.report.outcome(for: "hasCompletedOnboarding") == nil)
        #expect(!ImportFixtures.text(of: result.report).contains(ImportFixtures.secret))
        #expect(try result.exportData().range(of: Data(ImportFixtures.secret.utf8)) == nil)
    }

    @Test("Colors read as #RRGGBB or #RRGGBBAA, and nothing else")
    func colors() {
        #expect(SaneBarImporter.cgColor("#FF0000")?.alpha == 1)
        #expect(SaneBarImporter.cgColor("#FF000080")?.alpha ?? 0 > 0.49)
        #expect(SaneBarImporter.cgColor("FF0000") == nil)
        #expect(SaneBarImporter.cgColor("#GG0000") == nil)
        #expect(SaneBarImporter.cgColor("#FFF") == nil)
    }

    @Test("Items are named the way SaneBar names them, or not at all")
    func itemNames() {
        #expect(SaneBarImporter.identifier(for: "com.example.visible::axid:Item") == ImportFixtures.canonical("com.example.visible:Item"))
        #expect(SaneBarImporter.identifier(for: "com.apple.menuextra.wifi") == ImportFixtures.canonical(Self.wifi))
        #expect(SaneBarImporter.identifier(for: "com.example.visible::statusItem:1") == nil)
        #expect(SaneBarImporter.identifier(for: "com.example.visible") == nil)
        #expect(SaneBarImporter.identifier(for: "notabundle::axid:Item") == nil)
        #expect(SaneBarImporter.identifier(for: "com.example.visible::axid:") == nil)
    }

    @Test("Other versions, other apps' files and damaged files are refused")
    func refusals() {
        #expect(throws: MenuBarAppImportError.unsupportedVersion(.saneBar, 3)) {
            try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport(version: 3))
        }
        #expect(throws: MenuBarAppImportError.notThisApp(.saneBar)) {
            try SaneBarImporter.makeImport(exportFile: ImportFixtures.json(["version": 2, "settings": ["somethingElse": 1]]))
        }
        #expect(throws: MenuBarAppImportError.notThisApp(.saneBar)) {
            try SaneBarImporter.makeImport(exportFile: ImportFixtures.json(["entries": []]))
        }
        #expect(throws: MenuBarAppImportError.unreadable) {
            try SaneBarImporter.makeImport(exportFile: Data("{".utf8))
        }
    }
}
