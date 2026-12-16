//
//  Bartender73ImportTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawUI

/// Synthetic inputs. Preview, stored profiles and the settings report must agree.
@MainActor
@Suite("Bartender 6 and 7.3 settings migration")
struct Bartender73ImportTests {
    private let spacerID = "C0000000-0000-0000-0000-000000000001"
    private let clock = "status:com.example.clock::Clock"
    private let bell = "status:com.example.bell::Bell"

    private func portable(_ preset: [String: Any]) throws -> MenuBarAppImport {
        let domain: [String: Any] = [
            "GoldenGateProfileSchemaVersion": 1,
            "GoldenGateProfiles": [preset.merging(["id": "Work"]) { first, _ in first }],
        ]
        return try Bartender7Fixtures.makeImport(domain: domain).appImport(as: .bartender7)
    }

    @Test("Older gaps follow section order, labels and the placement marker")
    func oldGaps() throws {
        let first = "com.surteesstudios.Bartender-special.GapItem-1"
        let second = "com.surteesstudios.Bartender-special.GapItem-2"
        let third = "com.surteesstudios.Bartender-special.GapItem-3"
        let domain: [String: Any] = ["ProfileSettings": ["activeProfile": [
            "Show": [first, "com.example.visible-Item-0"],
            "Hide": ["special.NewItems", second],
            "AlwaysHide": [third],
            "GapItemWidths": [first: 26, third: 20],
            "GapItemLabels": [third: "Work"],
        ] as [String: Any]]]
        let result = try Bartender6Importer.makeImport(domain: domain, environment: ImportFixtures.environment)
        let profile = try #require(result.bundle.entries.first?.profile)
        let layout = profile.menuBarLayout
        let gaps = try #require(layout.spacers)
        try #require(gaps.count == 3)
        #expect(gaps.map(\.width) == [26, MenuBarSpacer.defaultWidth, 20])
        #expect(gaps.last?.content == .text("Work"))
        #expect(layout.savedSectionOrder["visible"]?.first == gaps.first?.identifier)
        #expect(layout.savedSectionOrder["hidden"] == [gaps[1].identifier])
        #expect(layout.newItemsPlacement?.anchorIdentifier == gaps[1].identifier)
        #expect(layout.itemSectionMap?[gaps[2].identifier] == "alwaysHidden")
        #expect(profile.advancedSettings.enableAlwaysHiddenSection)
        #expect(result.report.entries(in: .spacers).first?.outcome.isImported == true)
    }

    @Test("Portable gaps insert at their source indices before unnamed items are filtered")
    func sectionOrder() throws {
        let otherID = "C0000000-0000-0000-0000-000000000002"
        let spacers: [[String: Any]] = [
            ["id": otherID, "width": 14, "section": ["hidden": [:]], "order": 3, "content": ["kind": "divider"]],
            ["id": spacerID, "width": 19, "section": "hidden", "order": 1, "content": ["kind": ["emoji": [:]], "value": "🌱"]],
        ]
        let result = try portable(["hiddenItemOrderKeys": [clock, "slot:com.example.unsaved:1", bell], "spacers": spacers])
        let layout = try #require(result.bundle.entries.first?.profile.menuBarLayout)
        let gaps = try #require(layout.spacers)
        try #require(gaps.count == 2)
        #expect(gaps.map(\.id.uuidString) == [spacerID, otherID])
        #expect(gaps.map(\.content) == [.text("🌱"), .divider])
        #expect(layout.itemOrder?["hidden"] == ["com.example.clock:Clock", gaps[0].identifier, gaps[1].identifier, "com.example.bell:Bell"])
        #expect(layout.itemOrder == layout.savedSectionOrder)
        #expect(MenuBarAppImportPreview(result).profiles.first?.hiddenCount == 4)
    }

    @Test("An explicit empty spacer collection clears gaps. Missing or unreadable input keeps them")
    func emptyOrUnreadable() throws {
        let empty = try portable(["spacers": []])
        #expect(empty.bundle.entries.first?.profile.menuBarLayout.spacers == [])
        let none = try portable([:])
        #expect(none.bundle.entries.first?.profile.menuBarLayout.spacers == nil)
        for bad: Any in [false, ["id": spacerID], ["id": spacerID, "width": false, "section": "hidden", "order": 0] as [String: Any],
                         ["id": spacerID, "width": 18, "section": "future", "order": 0] as [String: Any],
                         ["id": spacerID, "width": 18, "section": "visible", "order": -1] as [String: Any]] {
            let result = try portable(["spacers": [bad]])
            #expect(result.bundle.entries.first?.profile.menuBarLayout.spacers == nil)
            #expect(result.report.entries(in: .spacers).first?.outcome.isImported == false)
        }
    }

    @Test("Repeated spacer identities and unplaced legacy metadata cannot add extra gaps")
    func repeatedAndUnplaced() throws {
        let gap: [String: Any] = ["id": spacerID, "width": 10, "section": "visible", "order": 0]
        let result = try portable(["spacers": [gap, gap], "shownItemOrderKeys": ["status:com.surteesstudios.Bartender::GoldenGateSpacer.\(spacerID)"]])
        let layout = try #require(result.bundle.entries.first?.profile.menuBarLayout)
        #expect(layout.spacers?.count == 1)
        #expect(layout.savedSectionOrder["visible"]?.count == 1)
        #expect(result.report.entries(in: .spacers).contains { !$0.outcome.isImported })
        let orphan: [String: Any] = ["Show": [], "GapItemWidths": ["special.GapItem-8": 10]]
        let legacy = try Bartender6Importer.makeImport(domain: ["ProfileSettings": ["activeProfile": orphan]])
        #expect(legacy.bundle.entries.first?.profile.menuBarLayout.spacers == nil)
        #expect(legacy.report.entries(in: .spacers).first?.outcome.isImported == false)
    }

    @Test("A short group cannot take members from a later valid group")
    func groups() throws {
        let invalid = "special.SubItem-A"
        let valid = "special.SubItem-B"
        let result = try portable([
            "hiddenItemOrderKeys": [valid],
            "subItemItems": [invalid: [clock], valid: [clock, bell]],
            "subItemTitles": [invalid: "Small", valid: "Timers"],
            "insertionTarget": ["section": "hidden", "beforeKey": valid],
            "widgets": [["script": ImportFixtures.secret]],
        ])
        let layout = try #require(result.bundle.entries.first?.profile.menuBarLayout)
        let group = try #require(layout.itemGroups?.groups.first)
        #expect(group.name == "Timers")
        #expect(group.memberIdentifiers == layout.savedSectionOrder["hidden"])
        #expect(layout.newItemsPlacement?.anchorIdentifier == group.memberIdentifiers.first)
        #expect(result.report.outcome(for: "Small") == .notImported(reason: .undersizedGroup))
        #expect(result.report.entries(in: .widgets).first?.outcome == .notImported(reason: .widgets))
        #expect(try result.exportData().range(of: Data(ImportFixtures.secret.utf8)) == nil)
    }

    @Test("Conflicting global and item shortcuts keep the current bindings and explain the conflict")
    func incomingConflicts() throws {
        let search = "KeyboardShortcuts_quickSearch"
        let item = "KeyboardShortcuts_golden-gate-item-" + clock
        let zen = "KeyboardShortcuts_toggleZenMode"
        let combination = ["carbonKeyCode": 11, "carbonModifiers": 0x100]
        var domain = Bartender7Fixtures.presetDomain()
        domain[item] = combination
        domain[search] = combination
        domain[zen] = combination
        let available = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(available.report.outcome(for: search)?.isImported == true)
        #expect(available.report.outcome(for: zen) == .notImported(reason: .shortcutTaken))
        #expect(available.report.outcome(for: item) == .notImported(reason: .shortcutTaken))
        let previous = Data("[3,8]".utf8)
        var base = Bartender7ProfileTemplate.defaultBase
        base.hotkeys = [HotkeyAction.searchMenuBarItems.rawValue: previous]
        base.menuBarLayout.itemHotkeys = ["com.example.clock:Clock": Data("[6,9]".utf8)]
        let saved = [HotkeyOwner(kind: .notch, id: "other"): KeyCombination(key: .b, modifiers: .command)]
        let taken = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base, savedShortcuts: saved))
        let profile = try #require(taken.bundle.entries.first?.profile)
        #expect(profile.hotkeys == base.hotkeys)
        #expect(profile.menuBarLayout.itemHotkeys == base.menuBarLayout.itemHotkeys)
        #expect(taken.report.outcome(for: search) == .notImported(reason: .shortcutTaken))
        #expect(taken.report.outcome(for: item) == .notImported(reason: .shortcutTaken))
    }

    @Test("A cleared item shortcut leaves other items alone, and an older recorder reports its override")
    func clears() throws {
        var domain = Bartender7Fixtures.presetDomain()
        let item = "KeyboardShortcuts_golden-gate-item-" + clock
        domain[item] = false
        domain["hotkey"] = ["keyCode": 11, "modifierFlags": 1 << 20]
        domain["KeyboardShortcuts_showHiddenItems"] = false
        var base = Bartender7ProfileTemplate.defaultBase
        let kept = ["com.example.bell:Bell": Data("[3,8]".utf8)]
        base.menuBarLayout.itemHotkeys = kept
        base.menuBarLayout.itemHotkeys?["com.example.clock:Clock"] = Data("[6,9]".utf8)
        let result = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base))
        #expect(result.bundle.entries.first?.profile.menuBarLayout.itemHotkeys == kept)
        #expect(result.report.outcome(for: item) == .imported(note: "cleared"))
        #expect(result.report.outcome(for: "hotkey") == .notImported(reason: .supersededShortcut))
        #expect(result.report.outcome(for: "KeyboardShortcuts_showHiddenItems") == .imported(note: "cleared"))
    }

    @Test("Malformed codes and unsupported modifiers never become plain typing shortcuts")
    func malformedShortcut() {
        for fields: [String: Any] in [
            ["carbonKeyCode": true, "carbonModifiers": 256], ["carbonKeyCode": 4, "carbonModifiers": -1],
            ["carbonKeyCode": 4, "carbonModifiers": false], ["keyCode": 4, "modifierFlags": "command"],
            ["keyCode": 4, "modifiers": 1], ["keyCode": 4, "modifiers": 0],
        ] {
            #expect(Bartender7Shortcuts.encodedCombination(fields) == nil)
        }
    }

    @Test("The same legacy gap keeps its identity across files, reads and width edits")
    func stableLegacyGaps() throws {
        let key = "com.surteesstudios.Bartender-special.GapItem-3"
        func read(_ width: Int) throws -> MenuBarSpacer {
            let preset: [String: Any] = ["Show": [key], "GapItemWidths": [key: width]]
            let prefs = ImportFixtures.plist(["ProfileSettings": ["activeProfile": preset]])
            let result = try Bartender6Importer.makeImport(preferencesFile: prefs)
            return try #require(result.bundle.entries.first?.profile.menuBarLayout.spacers?.first)
        }
        let narrow = try read(10)
        let wide = try read(30)
        #expect(narrow.identifier == wide.identifier)
        #expect(narrow.width != wide.width)
    }

    @Test("A spacer named in both the position table and another section is placed once at its explicit location")
    func spacerAlias() throws {
        let key = "status:com.surteesstudios.Bartender::GoldenGateSpacer.\(spacerID)"
        let record: [String: Any] = ["id": spacerID, "width": 9999, "section": "hidden", "order": 0,
                                     "content": ["kind": "symbol", "value": "timer"]]
        let result = try portable([
            "spacers": [record],
            "menuBarAgentOrder": [key, clock],
            "insertionTarget": ["section": "hidden", "beforeKey": key],
        ])
        let layout = try #require(result.bundle.entries.first?.profile.menuBarLayout)
        let spacer = try #require(layout.spacers?.first)
        #expect(layout.savedSectionOrder["visible"] == ["com.example.clock:Clock"])
        #expect(layout.savedSectionOrder["hidden"] == [spacer.identifier])
        #expect(layout.newItemsPlacement?.anchorIdentifier == spacer.identifier)
        #expect(spacer.width == MenuBarSpacer.maxWidth && spacer.content == .symbol("timer"))
        #expect(result.report.entries(in: .spacers).count == 1)
        #expect(result.report.entries(in: .spacers).first?.outcome.detail != nil)
    }

    @Test("Profile selection and shortcuts recognize either spelling of an exported UUID")
    func presetIdentity() throws {
        let id = "A0000000-0000-0000-0000-000000000001"
        let key = "KeyboardShortcuts_golden-gate-profile-" + id.lowercased()
        var domain: [String: Any] = [
            "GoldenGateProfileSchemaVersion": 1,
            "GoldenGateProfiles": [["id": id, "name": "Work"]],
            "GoldenGateSelectedProfileID": id.lowercased(),
            "GoldenGateShowsAppIconBadges": true,
            key: ["carbonKeyCode": 11, "carbonModifiers": 256],
        ]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.selectedProfileIndex == 0)
        #expect(result.bundle.entries.first?.applyShortcut != nil)
        #expect(result.bundle.entries.first?.profile.generalSettings.showAppIconsInLayout == true)
        #expect(result.report.outcome(for: key)?.isImported == true)
        domain["KeyboardShortcuts_quickSearch"] = domain[key]
        let taken = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(taken.report.outcome(for: key) == .notImported(reason: .shortcutTaken))
    }

    @Test("The current hidden order doesn’t erase a missing Always Hidden list")
    func partialOrder() throws {
        let domain: [String: Any] = [
            "ProfileSettings": ["activeProfile": ["Show": [clock], "AlwaysHide": [bell]]],
            "GoldenGateHiddenItemOrderKeys": [clock],
        ]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        let layout = try #require(result.bundle.entries.first?.profile.menuBarLayout)
        #expect(layout.savedSectionOrder["visible"] == nil)
        #expect(layout.savedSectionOrder["hidden"] == ["com.example.clock:Clock"])
        #expect(layout.savedSectionOrder["alwaysHidden"] == ["com.example.bell:Bell"])
        let alwaysOnly = try Bartender7Fixtures.makeImport(domain: ["GoldenGateAlwaysHiddenItemOrderKeys": [bell]])
        #expect(alwaysOnly.bundle.entries.first?.profile.menuBarLayout.itemOrder?["alwaysHidden"] == ["com.example.bell:Bell"])
    }

    @Test("A shown position with a different spelling cannot reveal a hidden item")
    func concealmentWins() throws {
        let result = try portable([
            "menuBarAgentOrder": [clock, bell],
            "hiddenItemOrderKeys": ["item:com.example.clock:Clock:1", "item:com.example.bell:Bell:0"],
            "alwaysHiddenItemOrderKeys": ["axid:com.example.bell:com.example.bell:Bell"],
            "insertionTarget": ["section": "visible", "beforeKey": bell],
        ])
        let layout = try #require(result.bundle.entries.first?.profile.menuBarLayout)
        #expect(layout.savedSectionOrder["visible"] == nil)
        #expect(layout.savedSectionOrder["hidden"] == ["com.example.clock:Clock"])
        #expect(layout.savedSectionOrder["alwaysHidden"] == ["com.example.bell:Bell"])
        #expect(layout.newItemsPlacement?.anchorIdentifier == nil)
        #expect(result.report.outcome(for: "Work: new items placement") == .notImported(reason: .defaultPlacement))
    }

    @Test("Only the last preset assigned to a display can keep it when imported")
    func displayConflict() throws {
        let display = "A0000000-0000-4000-8000-000000000001"
        let presets: [[String: Any]] = [
            ["id": "One", "automaticDisplayIdentifiers": [display.lowercased()]],
            ["id": "Two", "automaticDisplayIdentifiers": [display]],
        ]
        let domain: [String: Any] = [
            "GoldenGateProfileSchemaVersion": 1, "GoldenGateProfiles": presets,
            "HideSecondaryMenuBarItems": true, "hideSecondaryMonitorItems": true,
        ]
        let result = try Bartender7Fixtures.makeImport(domain: domain).appImport(as: .bartender7)
        #expect(result.bundle.entries.map(\.associatedDisplayUUID) == [nil, display])
        #expect(result.report.outcome(for: "One: automatic display") == .notImported(reason: .displayTaken))
        #expect(result.report.outcome(for: "Two: automatic display")?.isImported == true)
        #expect(result.report.outcome(for: "HideSecondaryMenuBarItems") == .notImported(reason: .inactiveDisplayItems))
        #expect(result.report.outcome(for: "hideSecondaryMonitorItems") == .notImported(reason: .inactiveDisplayItems))
    }

    @Test("Unmodified function keys survive both keyboard shortcut formats")
    func functionKeys() {
        #expect(Bartender7Shortcuts.encodedCombination(["carbonKeyCode": 105, "carbonModifiers": 0]) != nil)
        #expect(Bartender7Shortcuts.encodedCombination(["keyCode": 105, "modifierFlags": 1 << 23]) != nil)
        #expect(Bartender7Shortcuts.encodedCombination(["carbonKeyCode": 11, "carbonModifiers": 0]) == nil)
    }

    @Test("The newer overflow switch wins conflicts, and a malformed switch never overrides a valid one")
    func overflowPrecedence() throws {
        let current = "GoldenGateBartenderBarAutoEnablesForOverflow"
        let legacy = "bartenderBar.autoEnablesForOverflow"
        var domain = Bartender7Fixtures.presetDomain()
        domain[current] = false
        domain[legacy] = true
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.bundle.entries.count == 2)
        #expect(result.bundle.entries.allSatisfy { $0.profile.generalSettings.useThawBarOnNativeOverflow == false })
        #expect(result.report.outcome(for: current)?.isImported == true)
        #expect(result.report.outcome(for: legacy) == .notImported(reason: .supersededOverflow))

        domain[current] = 2
        let fallback = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(fallback.bundle.entries.allSatisfy { $0.profile.generalSettings.useThawBarOnNativeOverflow == true })
        #expect(fallback.report.outcome(for: current) == .notImported(reason: .unreadable))
        #expect(fallback.report.outcome(for: legacy)?.isImported == true)
    }

    @Test("Missing, unreadable or profile-less overflow choices leave the existing fallback alone")
    func overflowNeedsReadableChoiceAndProfile() throws {
        let key = "bartenderBar.autoEnablesForOverflow"
        var base = Bartender7ProfileTemplate.defaultBase
        base.generalSettings.useThawBarOnNativeOverflow = false
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        let unchanged = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base))
        #expect(unchanged.bundle.entries.first?.profile.generalSettings.useThawBarOnNativeOverflow == false)
        #expect(unchanged.report.outcome(for: key) == nil)
        domain[key] = ["enabled": true]
        let unreadable = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base))
        #expect(unreadable.bundle.entries.first?.profile.generalSettings.useThawBarOnNativeOverflow == false)
        #expect(unreadable.report.outcome(for: key) == .notImported(reason: .unreadable))
        let noLayout = try Bartender7Fixtures.makeImport(domain: [key: true, "TriggerSettings": Bartender7Fixtures.legacyTriggers()])
        #expect(noLayout.bundle.entries.isEmpty)
        #expect(noLayout.report.outcome(for: key) == .notImported(reason: .noSavedLayout))
    }

    @Test("Hover delay is bounded, and only the empty-bar timer sets automatic rehide")
    func revealTiming() {
        let delay = "GoldenGateEmptyMenuBarAutoHideDelay"
        for (choice, seconds) in [("None", 0.0), ("10s", 10.0), ("20s", 20.0), ("30s", 30.0)] {
            let settings = Bartender7Settings(domain: ["MouseOverDelay": 0.35, delay: choice, "GoldenGateBartenderBarAutoHideDelay": "10s"])
            #expect(settings.advanced.showOnHoverDelay == 0.35)
            #expect(settings.report.outcome(for: "MouseOverDelay")?.isImported == true)
            #expect(settings.report.outcome(for: delay)?.isImported == true)
            #expect(settings.general.autoRehide == (seconds > 0))
            if seconds > 0 {
                #expect(settings.general.rehideStrategyRawValue == RehideStrategy.timed.rawValue)
                #expect(settings.general.rehideInterval == seconds)
            }
        }
        let numeric = Bartender7Settings(domain: ["MouseOverDelay": 3.5, delay: 12])
        #expect(numeric.advanced.showOnHoverDelay == 1)
        #expect(numeric.general.rehideInterval == 12)
        for bad: Any in [true, -1, Double.infinity, "90s"] {
            let malformed = Bartender7Settings(domain: ["MouseOverDelay": bad, delay: bad])
            #expect(malformed.report.outcome(for: "MouseOverDelay") == .notImported(reason: .unreadable))
            #expect(malformed.report.outcome(for: delay) == .notImported(reason: .unreadable))
        }
    }

    @Test("An import leaves screen capture, temporary moves and automatic hiding to the user")
    func globalChoicesStayOut() throws {
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        let previewKeys = ["GoldenGateBarItemImageMode", "GoldenGateShowsBarItemImages", "GoldenGateDisableScreenRecording"]
        for key in previewKeys { domain[key] = false }
        domain["GoldenGateShowBehavior"] = "right"
        domain["GoldenGateHideShownItemsWhenRevealingHidden"] = true
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        for key in previewKeys {
            #expect(result.report.outcome(for: key) == .notImported(reason: .itemPreviews))
        }
        #expect(result.report.outcome(for: "GoldenGateShowBehavior") == .notImported(reason: .showPosition))
        #expect(result.report.outcome(for: "GoldenGateHideShownItemsWhenRevealingHidden") == .notImported(reason: .hideShownItems))
    }

    @Test("Unrecognized or newer settings formats do not fall back to a blank layout")
    func malformedFormat() throws {
        for value: Any in ["newer", false, 1.25, NSNull()] {
            let document = ImportFixtures.json(["format": Bartender7Source.configurationFormat, "formatVersion": value, "profiles": []] as [String: Any])
            #expect(throws: Bartender7Source.SourceError.unreadable) {
                try Bartender7Source.domain(fromConfigurationFile: document)
            }
        }
    }
}
