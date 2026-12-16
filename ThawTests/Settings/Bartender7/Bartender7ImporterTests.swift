//
//  Bartender7ImporterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

/// A Bartender 7 user's presets, settings and shortcuts arrive as Rebrab profiles,
/// and everything that can't come along is named in the report with a reason.
@MainActor
@Suite("Bartender 7 import", .windowsOffDesktop)
struct Bartender7ImporterTests {
    private static let wifi = "com.apple.MenuBarAgent:com.apple.menuextra.wifi"
    private static let battery = "com.apple.MenuBarAgent:com.apple.menuextra.battery"
    private static let focus = "com.apple.MenuBarAgent:com.apple.menuextra.focusmode"
    private static let clock = "com.apple.MenuBarAgent:com.apple.menuextra.clock"

    private static func canonical(_ identifier: String) -> String {
        MenuBarItemTag.canonicalPersistentIdentifier(identifier)
    }

    private static func onlyProfile(_ result: Bartender7Import) throws -> Profile {
        try #require(result.bundle.entries.count == 1)
        return result.bundle.entries[0].profile
    }

    // MARK: Simple layout mode

    @Test("The older active profile becomes one Rebrab profile in the same left-to-right order")
    func simpleLayoutSections() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain())
        let layout = try Self.onlyProfile(result).menuBarLayout

        #expect(layout.itemOrder?["visible"] == [Self.focus, Self.battery, Self.wifi])
        let gap = try #require(layout.spacers?.first)
        #expect(gap.width == 20)
        #expect(layout.itemOrder?["hidden"] == [
            Self.canonical("com.example.monitor:MeterA"),
            Self.canonical("com.example.my-app:Item-0"),
            Self.canonical("com.example.monitor:MeterB"),
            Self.canonical("com.example.monitor:MeterC"),
            gap.identifier,
            Self.canonical("com.apple.systemuiserver:TimeMachine.TMMenuExtraHost"),
        ])
        #expect(layout.itemOrder?["alwaysHidden"] == [Self.canonical("com.example.monitor:Charge")])
        #expect(layout.savedSectionOrder == layout.itemOrder ?? [:])
        #expect(layout.itemSectionMap?[Self.wifi] == "visible")
        #expect(layout.itemSectionMap?[Self.canonical("com.example.monitor:Charge")] == "alwaysHidden")
    }

    @Test("The older presets' all-other-items marker becomes where new items land")
    func newItemsMarker() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain())
        let placement = try Self.onlyProfile(result).menuBarLayout.newItemsPlacement
        #expect(placement == MenuBarItemManager.NewItemsPlacement(
            sectionKey: "hidden",
            anchorIdentifier: Self.canonical("com.apple.systemuiserver:TimeMachine.TMMenuExtraHost"),
            relation: .leftOfAnchor
        ))
        #expect(result.report.outcome(for: "special.AllOtherItems") == nil)
    }

    @Test("Items in Always Hidden switch Rebrab's Always Hidden section on")
    func alwaysHiddenSwitchesOn() throws {
        let profile = try Self.onlyProfile(Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain()))
        #expect(profile.advancedSettings.enableAlwaysHiddenSection)
    }

    @Test("A Bartender group becomes a Rebrab group and its members sit where the group sat")
    func groupsCarryOver() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain())
        let groups = try #require(Self.onlyProfile(result).menuBarLayout.itemGroups?.groups)
        #expect(groups.count == 1)
        #expect(groups.first?.name == "Monitors")
        #expect(groups.first?.memberIdentifiers == [
            Self.canonical("com.example.monitor:MeterB"),
            Self.canonical("com.example.monitor:MeterC"),
        ])
        #expect(result.report.outcome(for: "Monitors")?.isImported == true)
    }

    @Test("Bartender's own icon is skipped and its placed gaps become Rebrab spacers")
    func ownItemsAndSpacersAreReported() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain())
        #expect(result.report.outcome(for: "com.surteesstudios.Bartender-setapp-statusItem")
            == .notImported(reason: Bartender7ImportReason.ownItem))
        let spacers = result.report.entries(in: .spacers)
        #expect(spacers.map(\.subject) == ["Profile: 1 spacer(s)"])
        #expect(spacers.first?.outcome.isImported == true)
        let placed = try Self.onlyProfile(result).menuBarLayout.itemOrder?.values.flatMap(\.self) ?? []
        #expect(!placed.contains { $0.contains("surteesstudios") })
    }

    @Test("Bartender Bar, login and settings without a profile field are mapped or reported")
    func behaviorSettings() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain())
        let profile = try Self.onlyProfile(result)
        #expect(profile.generalSettings.useThawBar)
        #expect(!profile.generalSettings.useThawBarOnlyOnNotchedDisplay)
        #expect(result.report.outcome(for: "launchAtLogin.isEnabled") == .notImported(reason: Bartender7ImportReason.notInProfiles))
        #expect(result.report.outcome(for: "UseBartenderBar")?.isImported == true)
        #expect(result.report.outcome(for: "MouseExitDelay")?.isImported == false)
        #expect(result.report.outcome(for: "HideShownItemsWhen")?.isImported == false)
        #expect(result.report.outcome(for: "SimpleLayoutModeEnabled")?.isImported == false)
        #expect(result.report.outcome(for: "GoldenGateHidingMode") == nil)
    }

    @Test("Turning off the overflow fallback carries over without disabling the ordinary Bar")
    func overflowSwitchIsReported() throws {
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain["GoldenGateBartenderBarAutoEnablesForOverflow"] = false
        domain["bartenderBar.autoEnablesForOverflow"] = false
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        let candidate = result.appImport(as: .bartender7)
        let decoded = try ThawProfileImporter.decoder().decode(ProfileExportBundle.self, from: candidate.exportData())
        let profile = try #require(decoded.entries.first?.profile)
        #expect(profile.generalSettings.useThawBarOnNativeOverflow == false)
        #expect(profile.generalSettings.useThawBar)
        let bar = try #require(MenuBarAppImportPreview(candidate).groups.first { $0.area == .bartenderBar })
        for key in ["GoldenGateBartenderBarAutoEnablesForOverflow", "bartenderBar.autoEnablesForOverflow"] {
            let lines = bar.imported.filter { $0.subject == key }
            #expect(lines.count == 1)
            #expect(lines.first?.outcome.detail?.key == "Allows hidden items to open in the menu bar when they fit, even if macOS shows overflow.")
            #expect(!bar.notImported.contains { $0.subject == key })
        }
    }

    /// Rebrab's launch at login is a login item outside profiles, which an import never registers (#518). Each value gets
    /// one outcome on every path: the importer's own report, the Bartender 7 preview's, and Bartender 6's.
    @Test("Launch at login is reported not imported, the same way on every path")
    func launchAtLoginIsReportedTheSameEverywhere() throws {
        let key = "launchAtLogin.isEnabled"
        let cases: [(value: Any, outcome: Bartender7ImportReport.Outcome)] = [
            (true, .notImported(reason: Bartender7ImportReason.notInProfiles)),
            (false, .notImported(reason: Bartender7ImportReason.notInProfiles)),
            (["on": true], .notImported(reason: Bartender7ImportReason.unreadable)),
        ]
        for (value, outcome) in cases {
            var domain = Bartender7Fixtures.simpleLayoutDomain()
            domain[key] = value
            var bartender6 = ImportFixtures.bartender6Domain()
            bartender6[key] = value
            let result = try Bartender7Fixtures.makeImport(domain: domain)
            let reports = try [
                result.report,
                result.appImport(as: .bartender7).report,
                Bartender6Importer.makeImport(domain: bartender6, environment: ImportFixtures.environment).report,
            ]
            for report in reports {
                #expect(report.outcome(for: key) == outcome, "\(value)")
            }
        }
    }

    @Test("Top Shelf settings are each reported as not imported")
    func topShelfIsReported() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain())
        let subjects = Set(result.report.entries(in: .topShelf).map(\.subject))
        #expect(subjects == ["topShelfEnabled", "notchbar.trayEnabled", "notchbar.trayLeadingWidget", "notchbar.calendarEnabled"])
        #expect(result.report.entries(in: .topShelf).allSatisfy { $0.outcome == .notImported(reason: Bartender7ImportReason.topShelf) })
    }

    @Test("Secrets, caches and window frames never reach the report")
    func bookkeepingStaysOut() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain())
        let text = result.report.entries.map { "\($0.subject) \($0.outcome)" }.joined(separator: "\n")
        for hidden in ["wdsAuthToken", "SYNTHETIC-TOKEN", "cachedLatitude", "12.5", "NSWindow Frame", "GoldenGateColdStartCatalogV1"] {
            #expect(!text.contains(hidden), "\(hidden) leaked into the report")
        }
    }

    @Test("Transparent per-Space styling imports as no tint, border or shadow")
    func transparentStyling() throws {
        let profile = try Self.onlyProfile(Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain()))
        let appearance = profile.appearanceConfiguration
        #expect(appearance.staticConfiguration.tintKind == .noTint)
        #expect(!appearance.staticConfiguration.hasBorder)
        #expect(!appearance.staticConfiguration.hasShadow)
        #expect(!appearance.isDynamic)
        #expect(appearance.shapeKind == .noShape)
    }

    @Test("A copied preferences file reads the same as the live domain")
    func preferencesFile() throws {
        let domain = try Bartender7Source.domain(fromPreferencesFile: Bartender7Fixtures.simpleLayoutPreferencesFile())
        let fromFile = try Self.onlyProfile(Bartender7Fixtures.makeImport(domain: domain))
        let fromDomain = try Self.onlyProfile(Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.simpleLayoutDomain()))
        #expect(fromFile.menuBarLayout.itemOrder == fromDomain.menuBarLayout.itemOrder)
    }

    // MARK: macOS 27 presets

    @Test("Each preset becomes a profile, and the selected one is named")
    func presetsBecomeProfiles() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain())
        #expect(result.bundle.entries.map(\.profile.name) == ["Home", "Work"])
        #expect(result.selectedProfileIndex == 1)
        #expect(result.report.outcome(for: "Profile") == .notImported(reason: .replacedPreset))
    }

    @Test("Without a Shown order, the MenuBarAgent positions order the Shown items")
    func positionsOrderShownItems() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain())
        let home = result.bundle.entries[0].profile.menuBarLayout
        #expect(home.itemOrder?["visible"] == [Self.wifi, Self.battery])
        #expect(home.itemOrder?["hidden"] == [Self.canonical("com.example.notes:Item-0")])
        #expect(home.newItemsPlacement == MenuBarItemManager.NewItemsPlacement(sectionKey: "hidden", anchorIdentifier: nil, relation: .sectionDefault))
        #expect(!result.bundle.entries[0].profile.advancedSettings.enableAlwaysHiddenSection)
    }

    /// A preset's shortcut goes on the profile made from that preset, so it carries over only when the preset does (#518).
    @Test("A preset's shortcut is reported imported only when its preset is")
    func presetShortcutFollowsItsPreset() throws {
        let kept = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"
        let gone = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000009"
        let lost = Bartender7ImportReport.Outcome.notImported(reason: Bartender7ImportReason.presetNotImported)
        var domain = Bartender7Fixtures.presetDomain()
        domain[gone] = domain[kept]

        let presets = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(presets.report.outcome(for: kept) == .imported(note: "preset shortcut"))
        #expect(presets.report.outcome(for: gone) == lost, "its preset no longer exists")
        #expect(presets.bundle.entries.compactMap(\.applyShortcut).count == 1)

        domain["SimpleLayoutModeEnabled"] = true
        let simple = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(simple.report.outcome(for: kept) == lost, "Simple layout mode imports no macOS 27 preset")
        #expect(simple.report.outcome(for: gone) == lost)
        #expect(simple.appImport(as: .bartender7).report.outcome(for: kept) == lost, "the preview's reason")
        #expect(simple.bundle.entries.allSatisfy { $0.applyShortcut == nil })
    }

    /// A preset's shortcut that Rebrab already uses, in any of its four stores, could never apply the profile (HK-017),
    /// so the preview says so and the profile comes in without it, as the write would leave it (#526).
    @Test("A preset's shortcut Rebrab already uses is reported not imported, and its profile comes in without it",
          arguments: HotkeyOwner.Kind.allCases)
    func takenPresetShortcut(heldBy kind: HotkeyOwner.Kind) throws {
        let work = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"
        let free = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain())
        #expect(free.report.outcome(for: work) == .imported(note: "preset shortcut"))
        let workShortcut = try #require(free.bundle.entries[1].applyShortcut)
        let combination = try #require(try HotkeyBindingStore.combination(from: workShortcut))

        var environment = Bartender7Importer.Environment()
        environment.savedShortcuts = [HotkeyOwner(kind: kind, id: "saved"): combination]
        let taken = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain(), environment: environment)
        #expect(taken.report.outcome(for: work) == .notImported(reason: Bartender7ImportReason.shortcutTaken))
        #expect(taken.appImport(as: .bartender7).report.outcome(for: work) == .notImported(reason: Bartender7ImportReason.shortcutTaken))
        #expect(taken.bundle.entries[1].applyShortcut == nil)
    }

    /// The write gives a shortcut to the first profile that asks, so of two presets sharing one only the first gets it (#526).
    @Test("Of two presets with one shortcut, only the first is reported as getting it")
    func sharedPresetShortcut() throws {
        let home = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000001"
        let work = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"
        var domain = Bartender7Fixtures.presetDomain()
        domain[home] = domain[work]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.report.outcome(for: home) == .imported(note: "preset shortcut"))
        #expect(result.report.outcome(for: work) == .notImported(reason: Bartender7ImportReason.shortcutTaken))
        #expect(result.bundle.entries.map { $0.applyShortcut != nil } == [true, false])
    }

    /// Presets that repeat an id share its shortcut and its one report row; the first keeps it, so the row stays (#529).
    @Test("Of two presets with one id, the first keeps their shortcut and it is still reported imported")
    func repeatedPresetID() throws {
        let work = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"
        var domain = Bartender7Fixtures.presetDomain()
        let homeID = #""id": "B0000000-0000-0000-0000-000000000001""#, workID = #""id": "B0000000-0000-0000-0000-000000000002""#
        domain["GoldenGateProfiles"] = Bartender7Fixtures.json(Bartender7Fixtures.presets.replacingOccurrences(of: homeID, with: workID))
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.bundle.entries.map { $0.applyShortcut != nil } == [true, false])
        #expect(result.report.outcome(for: work) == .imported(note: "preset shortcut"))
        #expect(result.appImport(as: .bartender7).report.outcome(for: work) == .imported(note: "preset shortcut"))
    }

    @Test("Tagged keys, slot-only items, the insertion point, a display and a shortcut carry over")
    func presetDetails() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain())
        let entry = result.bundle.entries[1]
        let layout = entry.profile.menuBarLayout
        let gap = try #require(layout.spacers?.first)
        #expect(gap.width == 12 && gap.content == nil)
        #expect(layout.itemOrder?["visible"] == [gap.identifier, Self.wifi, Self.clock])
        #expect(layout.itemOrder?["hidden"] == [Self.battery])
        #expect(layout.pinnedHiddenBundleIDs.isEmpty)
        #expect(result.report.outcome(for: "slot:com.example.chat:com.example.chat:1")
            == .notImported(reason: Bartender7ImportReason.noStableName))
        #expect(result.report.outcome(for: "com.example.notes item named by its label")?.isImported == true)
        #expect(!result.report.entries.contains { $0.subject.hasPrefix("label:") })
        #expect(layout.itemOrder?["alwaysHidden"] == [Self.canonical("com.example.notes:Notes")])
        #expect(layout.newItemsPlacement == MenuBarItemManager.NewItemsPlacement(sectionKey: "visible", anchorIdentifier: Self.wifi, relation: .leftOfAnchor))
        #expect(entry.associatedDisplayUUID == "00000000-0000-4000-8000-00000000D15A")
        let shortcut = try JSONDecoder().decode(KeyCombination.self, from: try #require(entry.applyShortcut))
        #expect(shortcut.key.rawValue == 18)
        #expect(shortcut.modifiers == [.command, .option])
        #expect(result.report.entries(in: .spacers).count == 2)
        #expect(result.report.entries(in: .spacers).first?.outcome.detail?.key == "Applying this profile removes existing spacers.")
        #expect(result.report.outcome(for: "Work: controlCentreAllowedStates")
            == .notImported(reason: Bartender7ImportReason.perPresetApprovals))
    }

    @Test("The import is a valid profile file that round-trips through Rebrab's import format")
    func bundleRoundTrips() throws {
        let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain())
        try ProfileImportPolicy.validate(result.bundle)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ProfileExportBundle.self, from: encoder.encode(result.bundle))
        #expect(decoded.entries.map(\.profile.name) == ["Home", "Work"])
        #expect(decoded.entries[1].profile.menuBarLayout.itemOrder == result.bundle.entries[1].profile.menuBarLayout.itemOrder)
    }

    @Test("An exported configuration file imports its presets and settings")
    func configurationFile() throws {
        let domain = try Bartender7Source.domain(fromConfigurationFile: Data(Bartender7Fixtures.configurationFile.utf8))
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        let profile = try Self.onlyProfile(result)
        #expect(profile.name == "Exported")
        #expect(profile.generalSettings.useThawBar)
        #expect(profile.menuBarLayout.itemOrder?["visible"] == [Self.wifi])
        #expect(profile.menuBarLayout.itemOrder?["hidden"] == [Self.battery])
        #expect(result.report.outcome(for: "GoldenGateTriggerDocument") == nil)
    }

    @Test("A configuration file from a newer format is refused")
    func newerConfigurationIsRefused() {
        let newer = Bartender7Fixtures.configurationFile.replacingOccurrences(of: #""formatVersion": 1"#, with: #""formatVersion": 2"#)
        #expect(throws: Bartender7Source.SourceError.newerConfigurationFormat(2)) {
            try Bartender7Source.domain(fromConfigurationFile: Data(newer.utf8))
        }
    }

    @Test("Settings from another app are refused")
    func foreignDomainIsRefused() {
        #expect(throws: Bartender7ImportError.notBartenderPreferences) {
            try Bartender7Fixtures.makeImport(domain: ["ShowOnHover": true, "UseIceBar": true])
        }
    }

    @Test("More presets than one import may hold are refused before anything is built")
    func tooManyPresets() {
        let many = (0 ... ProfileImportPolicy.maxEntries).map { #"{"id": "P\#($0)", "name": "P\#($0)"}"# }.joined(separator: ",")
        let domain: [String: Any] = ["GoldenGateProfileSchemaVersion": 1, "GoldenGateProfiles": Bartender7Fixtures.json("[\(many)]")]
        #expect(throws: ProfileImportPolicy.ImportError.tooManyProfiles(ProfileImportPolicy.maxEntries + 1)) {
            try Bartender7Fixtures.makeImport(domain: domain)
        }
    }

    // MARK: Rebrab's own state

    @Test("Imported profiles keep Rebrab's own item names, display settings, shortcuts and look")
    func baseIsKept() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        base.menuBarLayout.customNames = ["com.example.notes:Item-0": "My notes"]
        base.menuBarLayout.itemHotkeys = ["com.example.notes:Item-0": Data("[1,8]".utf8)]
        base.hotkeys = ["ToggleZenMode": Data("[6,9]".utf8)]
        base.generalSettings.showOnScroll = false
        base.advancedSettings.hideApplicationMenus = false
        base.appearanceConfiguration.leftMargin = 7
        let environment = Bartender7Importer.Environment(base: base)
        var domain = Bartender7Fixtures.presetDomain()
        domain["UseBartenderBar"] = true

        let profile = try Bartender7Fixtures.makeImport(domain: domain, environment: environment).bundle.entries[0].profile
        #expect(profile.menuBarLayout.customNames == ["com.example.notes:Item-0": "My notes"])
        #expect(profile.menuBarLayout.itemHotkeys?["com.example.notes:Item-0"] == Data("[1,8]".utf8))
        #expect(profile.hotkeys["ToggleZenMode"] == Data("[6,9]".utf8))
        #expect(!profile.generalSettings.showOnScroll)
        #expect(profile.generalSettings.useThawBar)
        #expect(!profile.advancedSettings.hideApplicationMenus)
        #expect(profile.appearanceConfiguration.leftMargin == 7)
        #expect(profile.automation == nil)
    }

    // MARK: Hostile input

    @Test("A file that repeats one group key and inflates its lists stays bounded")
    func hostileListsAreBounded() throws {
        let group = "com.surteesstudios.Bartender-special.SubItem-G"
        let members = (0 ..< 50_000).map { "com.example.app\($0)-Item-0" }
        let domain: [String: Any] = ["ProfileSettings": ["activeProfile": [
            "Show": Array(repeating: group, count: 50_000),
            "Hide": (0 ..< 50_000).map { "com.example.other\($0)-Item-0" },
            "subItemItems": [group: members],
        ] as [String: Any]]]
        let clock = ContinuousClock()
        var result: Bartender7Import?
        let elapsed = try clock.measure { result = try Bartender7Fixtures.makeImport(domain: domain) }
        let layout = try #require(result?.bundle.entries.first?.profile.menuBarLayout)
        #expect((layout.itemOrder?["visible"]?.count ?? 0) <= ProfileImportPolicy.maxIdentifiersPerSection)
        #expect((layout.itemOrder?["hidden"]?.count ?? 0) <= ProfileImportPolicy.maxIdentifiersPerSection)
        #expect(elapsed < .seconds(10))
    }

    @Test("Damaged values are reported or skipped, never trusted")
    func damagedValues() throws {
        let domain: [String: Any] = [
            "UseBartenderBar": ["not": "a bool"],
            "GoldenGateEmptyMenuBarAutoHideDelay": -3,
            "GoldenGateProfiles": "{not json",
            "MenuBarStyle": #"{"colors":[{"color":[1, 2],"location":"x"}]}"#,
            "ProfileSettings": ["activeProfile": ["Show": [1, 2, "com.apple.controlcenter-WiFi"]]],
        ]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.report.outcome(for: "UseBartenderBar") == .notImported(reason: Bartender7ImportReason.unreadable))
        #expect(result.report.outcome(for: "GoldenGateEmptyMenuBarAutoHideDelay") == .notImported(reason: Bartender7ImportReason.unreadable))
        #expect(try Self.onlyProfile(result).menuBarLayout.itemOrder?["visible"] == [Self.wifi])
        #expect(try Self.onlyProfile(result).appearanceConfiguration.staticConfiguration.tintKind == .noTint)
    }

    @Test("A spacer can require Option-click for editing", arguments: [true, false])
    func spacerClickPreference(requireOption: Bool) throws {
        let key = "Gaps-RequireAltOrRightClickToShowGapPopup"
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain[key] = requireOption
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(try Self.onlyProfile(result).generalSettings.requireOptionForSpacerEdit == requireOption)
        #expect(result.report.outcome(for: key)?.isImported == true)
        domain[key] = "invalid"
        let refused = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(refused.report.outcome(for: key) == .notImported(reason: .unreadable))
    }

    @Test("The reason for skipping a spacer links to its settings")
    func spacerReasonNamesWhereSpacersLive() {
        #expect(Bartender7ImportReason.spacers.localized.key.contains("Settings › Layout › Spacers"))
        #expect(!Bartender7ImportReason.spacers.localized.key.localizedCaseInsensitiveContains("no spacers"))
    }
}
