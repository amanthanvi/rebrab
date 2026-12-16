//
//  Bartender7EdgeCaseTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw
import ThawUI

/// Cases where a Bartender 7 import must not overwrite, guess or drop: the
/// user's own Rebrab look and shortcuts, Simple layout mode, unknown apps,
/// partial triggers, unset Compatibility originals and foreign files.
@MainActor
@Suite("Bartender 7 import edge cases")
struct Bartender7EdgeCaseTests {
    private static let wifi = "com.apple.MenuBarAgent:com.apple.menuextra.wifi"

    private static let solidRed = #"{"A": {"menuBarStyling": {"backgroundColors": [{"color": [1, 0, 0, 1], "location": 0}], "shadow": true}}}"#

    // S1
    @Test("Bartender styling changes only tint, border, shadow and shape of the user's Rebrab appearance")
    func stylingKeepsBaseAppearance() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        base.appearanceConfiguration.leftMargin = 7
        base.appearanceConfiguration.isInset = false
        base.appearanceConfiguration.isDynamic = true
        base.appearanceConfiguration.thawBarAppearance.overridesMenuBar = true
        base.appearanceConfiguration.darkModeConfiguration.backgroundOpacity = 0.6
        var domain = Bartender7Fixtures.presetDomain()
        domain["MenuBarColoring-SpaceSettings"] = Self.solidRed

        let result = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base))
        let appearance = result.bundle.entries[0].profile.appearanceConfiguration
        #expect(appearance.leftMargin == 7)
        #expect(!appearance.isInset)
        #expect(appearance.isDynamic)
        #expect(appearance.thawBarAppearance.overridesMenuBar)
        #expect(appearance.darkModeConfiguration.backgroundOpacity == 0.6)
        #expect(appearance.darkModeConfiguration.tintKind == .solid)
        #expect(appearance.staticConfiguration.tintKind == .solid)
        #expect(appearance.staticConfiguration.hasShadow)
    }

    // S2
    @Test("In Simple layout mode the older layout wins and the macOS 27 presets are reported")
    func simpleModePrefersLegacyLayout() throws {
        var domain = Bartender7Fixtures.presetDomain()
        domain["SimpleLayoutModeEnabled"] = true
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.bundle.entries.map(\.profile.name) == ["Profile"])
        #expect(result.bundle.entries[0].profile.menuBarLayout.itemOrder?["hidden"] == [Self.wifi])
        #expect(result.report.outcome(for: "Home")?.isImported == false)
        #expect(result.report.outcome(for: "Work")?.isImported == false)
        // S10: the current layout is the selected one.
        #expect(result.selectedProfileIndex == 0)
    }

    // S3
    @Test("An older item name whose app isn't installed is reported instead of guessed")
    func unknownAppIsNotGuessed() throws {
        let domain: [String: Any] = ["ProfileSettings": ["activeProfile": ["Hide": ["com.example.unlisted-Item-0", "com.apple.controlcenter-WiFi"]]]]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.bundle.entries[0].profile.menuBarLayout.itemOrder?["hidden"] == [Self.wifi])
        #expect(result.report.outcome(for: "com.example.unlisted-Item-0") == .notImported(reason: Bartender7ImportReason.unknownApp))
    }

    @Test("Installed apps named by older item keys are found for the importer")
    func installedBundleIDs() {
        let domain: [String: Any] = [
            "ProfileSettings": ["activeProfile": ["Show": ["com.apple.finder-Item-0", "com.example.not-installed-Item-0"]]],
        ]
        let found = Bartender7Source.installedBundleIDs(namedIn: domain)
        #expect(found.contains("com.apple.finder"))
        #expect(!found.contains { $0.hasPrefix("com.example") })
    }

    // S4
    @Test("A shortcut cleared in Bartender is cleared in Rebrab when the profile applies")
    func clearedShortcutClearsRebrabs() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        let existing = Data("[3,8]".utf8)
        base.hotkeys = [HotkeyAction.toggleHiddenSection.rawValue: existing, "ToggleZenMode": existing]
        var domain = Bartender7Fixtures.presetDomain()
        domain["KeyboardShortcuts_showHiddenItems"] = false

        let profile = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base)).bundle.entries[0].profile
        let merged = ProfileHotkeyMerge.merged(current: base.hotkeys, profile: profile.hotkeys, knownActions: profile.hotkeyActions)
        #expect(merged[HotkeyAction.toggleHiddenSection.rawValue] == nil)
        #expect(merged["ToggleZenMode"] == existing)
    }

    @Test("The imported Bar works on notched screens and keeps unrelated display settings")
    func notchOnlyBarSettings() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        let desktop = DisplayThawBarConfiguration.defaultConfiguration.withUseThawBar(true).withGridColumns(9)
        let disconnected = DisplayThawBarConfiguration.defaultConfiguration.withItemSpacingOffset(4)
        base.displayConfigurations = ["desktop": desktop, "disconnected": disconnected]
        let screens: [NewDisplayBarSeed.Screen] = [
            .init(uuid: "laptop", name: "Laptop", hasNotch: true),
            .init(uuid: "desktop", name: "Desktop", hasNotch: false),
        ]
        let environment = Bartender7Importer.Environment(base: base, screens: screens)
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain["UseBartenderBar"] = true
        domain["BartenderBarOnlyOnNotchScreens"] = true

        let result = try Bartender7Fixtures.makeImport(domain: domain, environment: environment)
        let profile = try #require(result.bundle.entries.first?.profile)

        #expect(profile.globalDisplayConfiguration.useThawBar)
        #expect(profile.generalSettings.useThawBarOnlyOnNotchedDisplay)
        #expect(profile.displayConfigurations["laptop"]?.useThawBar == true)
        #expect(profile.displayConfigurations["desktop"] == desktop.withUseThawBar(false))
        #expect(profile.displayConfigurations["disconnected"] == disconnected)
        #expect(result.report.outcome(for: "Notch restriction for disconnected displays")?.isImported == false)
    }

    @Test("A restriction without a Bar switch keeps existing Bars and does not seed a disabled template")
    func restrictionWithoutBarSwitch() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        let desktop = DisplayThawBarConfiguration.defaultConfiguration.withUseThawBar(true)
        base.displayConfigurations = ["desktop": desktop, "offline": .defaultConfiguration]
        let screens: [NewDisplayBarSeed.Screen] = [
            .init(uuid: "laptop", name: "Laptop", hasNotch: true),
            .init(uuid: "desktop", name: "Desktop", hasNotch: false),
        ]
        var domain = Bartender7Fixtures.presetDomain()
        domain["BartenderBarOnlyOnNotchScreens"] = true

        let imported = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base, screens: screens))
        let profile = try #require(imported.bundle.entries.first?.profile)
        #expect(profile.displayConfigurations == base.displayConfigurations)
        #expect(profile.generalSettings.useThawBarOnlyOnNotchedDisplay)
        #expect(imported.report.outcome(for: "Notch restriction for disconnected displays") == nil)
        #expect(imported.report.outcome(for: "Notch restriction for existing displays")?.isImported == false)
    }

    @Test("Lifting the prior restriction restores a known unnotched display when the template is on")
    func liftsNotchRestriction() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        base.generalSettings.useThawBarOnlyOnNotchedDisplay = true
        base.globalDisplayConfiguration = .defaultConfiguration.withUseThawBar(true)
        let desktop = DisplayThawBarConfiguration.defaultConfiguration.withGridColumns(7)
        base.displayConfigurations = ["desktop": desktop, "offline": desktop]
        let screen = NewDisplayBarSeed.Screen(uuid: "desktop", name: "Desktop", hasNotch: false)
        var domain = Bartender7Fixtures.presetDomain()
        domain["BartenderBarOnlyOnNotchScreens"] = false

        let imported = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base, screens: [screen]))
        let profile = try #require(imported.bundle.entries.first?.profile)
        #expect(profile.displayConfigurations["desktop"] == desktop.withUseThawBar(true))
        #expect(profile.displayConfigurations["offline"] == desktop)
        #expect(!profile.generalSettings.useThawBarOnlyOnNotchedDisplay)
    }

    // S5
    @Test("Importing the Show all items shortcut switches Always Hidden on")
    func showAllEnablesAlwaysHidden() throws {
        var domain = Bartender7Fixtures.presetDomain()
        domain["GoldenGateProfiles"] = Bartender7Fixtures.json(#"[{"id": "P1", "name": "Only", "hiddenItemOrderKeys": ["module:WiFi"]}]"#)
        domain["KeyboardShortcuts_showAllItems"] = #"{"carbonKeyCode":0,"carbonModifiers":256}"#
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        let profile = result.bundle.entries[0].profile
        #expect(profile.hotkeys[HotkeyAction.toggleAlwaysHiddenSection.rawValue] != nil)
        #expect(profile.advancedSettings.enableAlwaysHiddenSection)
        #expect(result.report.outcome(for: "Always Hidden section")?.isImported == true)
    }

    // S6
    @Test("A trigger with a condition that doesn't parse is not imported")
    func unparseableConditionRejectsTrigger() {
        let document = #"""
        {"schemaVersion": 1, "triggers": [{"name": "Half read", "combination": {"any": {}},
          "action": {"showItems": {"stableKeys": ["module:WiFi"]}},
          "conditions": [{"configuration": {"appRunning": {"bundleIdentifier": "com.apple.Music"}}}, {"configuration": 42}]}]}
        """#
        var reader = Bartender7TriggerReader(knownBundleIDs: [], appName: { $0 })
        reader.read(domain: ["GoldenGateTriggerDocument": document])
        #expect(reader.drafts.isEmpty)
        #expect(reader.report.outcome(for: "Half read") == .notImported(reason: Bartender7ImportReason.triggerKind))
    }

    // S7
    @Test(
        "Older triggers need the exact app type, a supported choice and a real bundle identifier",
        arguments: [
            (["AppFocused"], ["App-BundleID": "com.apple.Music", "App-When": "Running"]),
            (["App"], ["App-BundleID": "Music App", "App-When": "Running"]),
            (["App"], ["App-BundleID": "com.apple.Music", "App-When": "Closed"]),
            (["App"], ["App-BundleID": "not.a bundle", "App-When": "Running"]),
            // Round 2: a trigger that doesn't say when it fires could be watching for anything.
            (["App"], ["App-BundleID": "com.apple.Music"]),
        ]
    )
    func legacyTriggerRequirements(types: [String], specific: [String: String]) {
        let trigger: [String: Any] = [
            "name": "T", "type": types, "triggerSpecificDict": specific,
            "menuBarItemsToActivate": ["com.apple.controlcenter-WiFi": "Wi-Fi"],
        ]
        var reader = Bartender7TriggerReader(knownBundleIDs: [], appName: { $0 })
        reader.read(domain: ["TriggerSettings": ["T1": trigger]])
        #expect(reader.drafts.isEmpty)
    }

    @Test("An older app trigger that watches the app running carries over")
    func legacyRunningTriggerImports() {
        let trigger: [String: Any] = [
            "name": "T", "type": ["App"], "triggerSpecificDict": ["App-BundleID": "com.apple.Music", "App-When": "Running"],
            "menuBarItemsToActivate": ["com.apple.controlcenter-WiFi": "Wi-Fi"],
        ]
        var reader = Bartender7TriggerReader(knownBundleIDs: [], appName: { $0 })
        reader.read(domain: ["TriggerSettings": ["T1": trigger]])
        #expect(reader.drafts.first?.conditions == [.appRunning(bundleID: "com.apple.Music", name: "com.apple.Music")])
    }

    // S8
    @Test("An Apple item preference that was unset stays recorded as unset")
    func unsetSystemItemOriginal() {
        let journal = Bartender7Fixtures.json(#"{"wifi": {}, "battery": {"value": null}, "sound": {"value": 2}}"#)
        let compatibility = Bartender7Compatibility(domain: ["GoldenGateCompatibilitySystemItemOriginals": journal], backups: [])
        #expect(compatibility.originalSystemItemValues == ["wifi": nil, "battery": nil, "sound": 2])
        #expect(!compatibility.isEmpty)
    }

    // S9
    @Test("A configuration file from another app is refused")
    func foreignConfigurationFile() throws {
        let foreign = Bartender7Fixtures.configurationFile.replacingOccurrences(of: "com.surteesstudios.bartender.config", with: "com.example.other")
        #expect(throws: Bartender7Source.SourceError.unreadable) {
            try Bartender7Source.domain(fromConfigurationFile: Data(foreign.utf8))
        }
        let headerless = #"{"profiles": [{"id": "X", "name": "X"}], "settings": {"SomethingElse": true}}"#
        let domain = try Bartender7Source.domain(fromConfigurationFile: Data(headerless.utf8))
        #expect(throws: Bartender7ImportError.notBartenderPreferences) {
            try Bartender7Fixtures.makeImport(domain: domain)
        }
        #expect(!Bartender7Importer.isBartenderDomain(["GoldenGateProfiles": [Any]()]))
    }

    // S11
    @Test("Every spacer in an older preset's lists is reported, even one without a stored width")
    func everySpacerReported() throws {
        let domain: [String: Any] = ["ProfileSettings": ["activeProfile": [
            "name": "P",
            "Show": ["com.surteesstudios.Bartender-special.GapItem-1", "com.surteesstudios.Bartender-special.GapItem-2"],
            "GapItemWidths": ["com.surteesstudios.Bartender-special.GapItem-1": 10],
        ] as [String: Any]]]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.report.entries(in: .spacers).map(\.subject) == ["P: 2 spacer(s)"])
    }

    // MARK: Review round 2

    @Test("In Simple layout mode with presets but no older preset, the current layout's order keys are imported")
    func simpleModeWithoutLegacyProfiles() throws {
        var domain = Bartender7Fixtures.presetDomain()
        domain["SimpleLayoutModeEnabled"] = true
        domain["ProfileSettings"] = nil
        domain["GoldenGateHiddenItemOrderKeys"] = ["module:WiFi"]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.bundle.entries.map(\.profile.name) == ["Bartender"])
        #expect(result.bundle.entries[0].profile.menuBarLayout.itemOrder?["hidden"] == [Self.wifi])
        #expect(result.report.outcome(for: "Home")?.isImported == false)
        #expect(result.selectedProfileIndex == 0)
    }

    @Test("Installed apps named only inside an older preset's groups are found too")
    func installedBundleIDsFromGroups() {
        let domain: [String: Any] = ["ProfileSettings": ["activeProfile": [
            "Show": ["com.surteesstudios.Bartender-special.SubItem-G"],
            "subItemItems": ["com.surteesstudios.Bartender-special.SubItem-G": ["com.apple.finder-Item-0"]],
        ] as [String: Any]]]
        #expect(Bartender7Source.installedBundleIDs(namedIn: domain).contains("com.apple.finder"))
    }

    @Test("A configuration file whose format isn't text is refused")
    func nonStringFormat() {
        let file = Bartender7Fixtures.configurationFile.replacingOccurrences(
            of: #""format": "com.surteesstudios.bartender.config""#,
            with: #""format": 42"#
        )
        #expect(file != Bartender7Fixtures.configurationFile)
        #expect(throws: Bartender7Source.SourceError.unreadable) {
            try Bartender7Source.domain(fromConfigurationFile: Data(file.utf8))
        }
    }
}
