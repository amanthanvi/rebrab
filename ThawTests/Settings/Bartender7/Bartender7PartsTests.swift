//
//  Bartender7PartsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

/// The pieces of a Bartender 7 import: item names, triggers, shortcuts,
/// styling and Compatibility mode's originals.
@MainActor
@Suite("Bartender 7 import parts")
struct Bartender7PartsTests {
    // MARK: Item keys

    @Test(
        "Every key family Bartender 7 writes names the same Rebrab item",
        arguments: [
            ("com.apple.controlcenter-WiFi", "com.apple.MenuBarAgent:com.apple.menuextra.wifi"),
            ("module:WiFi", "com.apple.MenuBarAgent:com.apple.menuextra.wifi"),
            ("axid:com.apple.MenuBarAgent:com.apple.MenuBarAgent:com.apple.menuextra.wifi", "com.apple.MenuBarAgent:com.apple.menuextra.wifi"),
            ("item:com.apple.MenuBarAgent:Wi-Fi:1", "com.apple.MenuBarAgent:com.apple.menuextra.wifi"),
            ("status:com.example.notes::Item-0", "com.example.notes:Item-0"),
            ("label:com.example.notes:com.example.notes:Notes", "com.example.notes:Notes"),
            ("com.example.notes-Item-0", "com.example.notes:Item-0"),
        ]
    )
    func itemKeys(key: String, expected: String) {
        let parsed = Bartender7ItemKey.parse(key, knownBundleIDs: ["com.example.notes"])
        #expect(parsed.rebrabIdentifier == MenuBarItemTag.canonicalPersistentIdentifier(expected))
    }

    @Test("Looking up apps refuses oversized, over-split and combining-scalar keys before allocating prefixes")
    func lookupBounds() {
        for raw in ["com.example" + String(repeating: "-", count: 40_000), "com.example" + String(repeating: "-a", count: 33),
                    "com.example-Name" + String(repeating: "\u{0301}", count: 1_000)] {
            #expect(Bartender7ItemKey.bundleIDCandidates(in: raw).isEmpty)
        }
        #expect(Bartender7ItemKey.bundleIDCandidates(in: "org.example.my-app-Name") == ["org.example.my", "org.example.my-app"])
    }

    @Test("A hyphenated key splits after the longest known bundle identifier")
    func hyphenatedSplit() {
        #expect(Bartender7ItemKey.parse("com.example.my-app-Item-0", knownBundleIDs: ["com.example.my-app"])
            == .item(namespace: "com.example.my-app", title: "Item-0"))
        // Without a known app the key is not guessed at; Apple's hosts are always known.
        #expect(Bartender7ItemKey.parse("com.example.my-app-Item-0", knownBundleIDs: []) == .unknownApp)
        #expect(Bartender7ItemKey.parse("com.apple.controlcenter-WiFi", knownBundleIDs: [])
            == .item(namespace: "com.apple.controlcenter", title: "WiFi"))
    }

    @Test("Bartender's own items, spacers, groups and slot-only keys are told apart")
    func specialKeys() {
        #expect(Bartender7ItemKey.parse("com.surteesstudios.Bartender-statusItem", knownBundleIDs: []) == .bartender)
        #expect(Bartender7ItemKey.parse("com.surteesstudios.Bartender-setapp-special.GapItem-3", knownBundleIDs: []) == .spacer)
        #expect(Bartender7ItemKey.parse("com.surteesstudios.Bartender-special.SubItem-X", knownBundleIDs: []) == .group("special.SubItem-X"))
        #expect(Bartender7ItemKey.parse("slot:com.example.chat:com.example.chat:2", knownBundleIDs: []) == .app(bundleID: "com.example.chat"))
        #expect(Bartender7ItemKey.parse("status:com.example.chat", knownBundleIDs: []) == .app(bundleID: "com.example.chat"))
        #expect(Bartender7ItemKey.parse("tahoe:unresolved-window:12", knownBundleIDs: []) == .unreadable)
        #expect(Bartender7ItemKey.parse("special.AllOtherItems", knownBundleIDs: []).isNewItemsMarker)
        #expect(!Bartender7ItemKey.parse("special.KeepAlreadyThereItems", knownBundleIDs: []).isNewItemsMarker)
        #expect(Bartender7ItemKey.parse("nohyphen", knownBundleIDs: []) == .unreadable)
        #expect(Bartender7ItemKey.parse("", knownBundleIDs: []) == .unreadable)
    }

    // MARK: Triggers

    @Test("App and battery rules arrive switched off, with any-of conditions together and duplicates reported")
    func triggers() throws {
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain["GoldenGateTriggerDocument"] = Bartender7Fixtures.json(Bartender7Fixtures.triggerDocument)
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        let sound = "com.apple.MenuBarAgent:com.apple.menuextra.sound"

        try #require(result.triggers.count == 5)
        #expect(result.triggers.allSatisfy { !$0.isEnabled })
        #expect(result.triggers[0].action == .showItems(targets: [.init(id: sound, name: "Sound")]))
        #expect(result.triggers[1].conditions == [.onBatteryPower])
        #expect(result.triggers[2].conditions == [.wifiDisconnected])
        #expect(result.triggers[3].combination == .any)
        #expect(result.triggers[3].conditions == [
            .appRunning(bundleID: "com.apple.Music", name: "Music"),
            .appRunning(bundleID: "com.apple.TV", name: "TV"),
        ])
        #expect(result.triggers[4].conditions == [.batteryLevel(comparison: .below, percent: 20)])

        let report = result.report
        #expect(report.outcome(for: "Battery on half charge") == .imported(note: Bartender7ImportReason.powerReview))
        #expect(report.outcome(for: "Wi-Fi gone") == .imported(note: Bartender7ImportReason.wifiReview))
        #expect(report.outcome(for: "Work preset at nine") == .notImported(reason: Bartender7ImportReason.triggerProfile))
        #expect(report.outcome(for: "Low battery") == .imported(note: Bartender7ImportReason.triggerReview))
        #expect(report.outcome(for: "Switch at work") == .notImported(reason: Bartender7ImportReason.triggerProfile))
        #expect(report.outcome(for: "Sound with Music") == .notImported(reason: .duplicateTrigger))
    }

    @Test("A trigger draft encodes with the Triggers module's field names")
    func triggerDraftShape() throws {
        let draft = Bartender7TriggerDraft(appBundleID: "com.apple.Music", appName: "Music", targets: [.init(id: "a:b", name: "B")])
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        #expect(Set(object.keys) == ["id", "conditions", "combination", "action", "isEnabled"])
        #expect(object["isEnabled"] as? Bool == false)
    }

    // MARK: Shortcuts

    @Test("Bartender's global, legacy and item shortcuts map to Rebrab actions and items")
    func shortcuts() throws {
        let domain: [String: Any] = [
            "KeyboardShortcuts_showHiddenItems": #"{"carbonKeyCode":11,"carbonModifiers":768}"#,
            "KeyboardShortcuts_toggleFiles": false,
            "KeyboardShortcuts_toggleTray": #"{"carbonKeyCode":17,"carbonModifiers":4096}"#,
            "KeyboardShortcuts_somethingNew": #"{"carbonKeyCode":1,"carbonModifiers":256}"#,
            "KeyboardShortcuts_showAllItems": #"{"carbonKeyCode":99999,"carbonModifiers":256}"#,
            "KeyboardShortcuts_golden-gate-item-1": #"{"carbonKeyCode":0,"carbonModifiers":2048}"#,
            "per-item-hotkeys": Bartender7Fixtures.json(#"[{"keyName": "golden-gate-item-1", "appName": "Notes", "appBundleIdentifier": "com.example.notes", "stableItemKey": "status:com.example.notes::Item-0"}]"#),
            "hotkeySearch": ["keyCode": 3, "modifierFlags": 1 << 20 | 1 << 18],
            "hotkeyKeyboardNav": ["keyCode": 4, "modifierFlags": 1 << 20],
        ]
        let shortcuts = Bartender7Shortcuts(domain: domain, knownBundleIDs: [])
        let decode = { (data: Data?) in try data.map { try JSONDecoder().decode(KeyCombination.self, from: $0) } }

        let hidden = try #require(try decode(shortcuts.actions[HotkeyAction.toggleHiddenSection.rawValue]))
        #expect(hidden.key.rawValue == 11)
        #expect(hidden.modifiers == [.command, .shift])
        let search = try #require(try decode(shortcuts.actions[HotkeyAction.searchMenuBarItems.rawValue]))
        #expect(search.modifiers == [.command, .control])
        #expect(shortcuts.actions[HotkeyAction.toggleAlwaysHiddenSection.rawValue] == nil)
        #expect(try decode(shortcuts.items["com.example.notes:Item-0"])?.modifiers == [.option])

        let report = shortcuts.report
        #expect(report.outcome(for: "KeyboardShortcuts_toggleFiles") == nil)
        #expect(report.outcome(for: "KeyboardShortcuts_toggleTray") == .notImported(reason: Bartender7ImportReason.topShelf))
        #expect(report.outcome(for: "KeyboardShortcuts_somethingNew") == .notImported(reason: Bartender7ImportReason.shortcutUnknown))
        #expect(report.outcome(for: "KeyboardShortcuts_showAllItems") == .notImported(reason: Bartender7ImportReason.shortcutUnreadable))
        #expect(report.outcome(for: "hotkeyKeyboardNav") == .imported(note: HotkeyAction.showItemHints.title))
        #expect(shortcuts.actions[HotkeyAction.showItemHints.rawValue] != nil)
    }

    @Test("The names Bartender's shortcuts map to are Rebrab's action names")
    func shortcutTargetsAreRealActions() {
        let actions = Set(HotkeyAction.allCases.map(\.rawValue))
        #expect(Set(Bartender7Shortcuts.actionNames.values).isSubset(of: actions))
    }

    // MARK: Styling

    @Test("One color becomes a solid tint; several become a gradient; differing Spaces are reported")
    func styling() throws {
        let spaces = """
        {"A": {"menuBarStyling": {"backgroundColors": [{"color": [255, 0, 0, 128], "location": 0}],
               "borderThickness": 2, "borderColor": [0, 0, 255, 255], "shadow": true, "defaultForNewSpace": true}},
         "B": {"menuBarStyling": {"backgroundColors": [{"color": [0, 0, 0, 0], "location": 0}]}}}
        """
        let (styling, report) = Bartender7Styling.read(domain: ["MenuBarColoring-SpaceSettings": spaces])
        var appearanceReport = Bartender7ImportReport()
        let solid = try #require(styling).appearance(over: .defaultConfiguration, report: &appearanceReport).staticConfiguration
        #expect(solid.tintKind == .solid)
        #expect(abs(solid.tintOpacity - 128.0 / 255.0) < 0.001)
        #expect(solid.hasShadow)
        #expect(solid.hasBorder)
        #expect(solid.borderWidth == 2)
        #expect(report.outcome(for: "MenuBarColoring-SpaceSettings")?.isImported == false)

        let legacy = #"{"colors":[{"color":{"red":1,"green":0,"blue":0,"alpha":1},"location":0},{"color":{"red":0,"green":0,"blue":1,"alpha":1},"location":1}],"shadow":false,"seperatePills":true,"shape":"bar"}"#
        let gradient = try #require(Bartender7Styling.read(domain: ["MenuBarStyle": legacy]).styling).appearance(over: .defaultConfiguration, report: &appearanceReport)
        #expect(gradient.staticConfiguration.tintKind == .gradient)
        #expect(gradient.staticConfiguration.tintGradient.stops.count == 2)
        #expect(gradient.shapeKind == .split)
    }

    // MARK: Compatibility mode

    @Test("Compatibility originals come from the journal first, then the oldest backup")
    func compatibilityOriginals() throws {
        let domain: [String: Any] = [
            "GoldenGateCompatibilityOriginalAllowedStates": ["com.example.notes": true],
            "GoldenGateCompatibilitySystemItemOriginals": ["battery": ["value": 8], "wifi": [String: Any]()],
            "GoldenGateMenuBarAgentOriginalPositions": ["module:WiFi": 120.0],
        ]
        let older = try Bartender7Fixtures.compatibilityBackup([("com.example.notes", false), ("com.example.chat", true)])
        let newer = try Bartender7Fixtures.compatibilityBackup([("com.example.chat", false), ("com.example.clock", true)])
        let compatibility = Bartender7Compatibility(domain: domain, backups: [older, newer])

        #expect(compatibility.originalAllowedStates == ["com.example.notes": true, "com.example.chat": true, "com.example.clock": true])
        #expect(compatibility.originalSystemItemValues == ["battery": 8, "wifi": nil])
        #expect(compatibility.originalPositions == ["module:WiFi": 120])
    }

    @Test("Backups read from a folder come oldest first, and damaged ones are skipped")
    func backupsFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bartender7-backups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appending(path: "b.plist")
        let second = folder.appending(path: "a.plist")
        try Bartender7Fixtures.compatibilityBackup([("com.example.notes", false)]).write(to: first)
        try Bartender7Fixtures.compatibilityBackup([("com.example.notes", true)]).write(to: second)
        try Data("not a plist".utf8).write(to: folder.appending(path: "c.plist"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: first.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: second.path)

        let backups = Bartender7Source.compatibilityBackups(in: folder)
        let compatibility = Bartender7Compatibility(domain: [:], backups: backups)
        #expect(compatibility.originalAllowedStates == ["com.example.notes": false])
    }

    @Test("A whole import reports the Compatibility originals it kept")
    func compatibilityInReport() throws {
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain["GoldenGateCompatibilityOriginalAllowedStates"] = Bartender7Fixtures.json(#"{"com.example.notes": true}"#)
        domain["GoldenGateHidingMode"] = "compatibility"
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.compatibility.originalAllowedStates == ["com.example.notes": true])
        #expect(result.report.entries(in: .compatibility).contains { $0.outcome.isImported })
        #expect(result.report.outcome(for: "GoldenGateHidingMode") == .notImported(reason: Bartender7ImportReason.hidingMode))
    }

    // MARK: Values

    @Test("Dates stored as 2001-based seconds, Unix seconds or ISO 8601 all read")
    func dates() {
        let expected = Date(timeIntervalSince1970: 1_790_000_000)
        #expect(Bartender7Values.date(expected.timeIntervalSinceReferenceDate) == expected)
        #expect(Bartender7Values.date(1_790_000_000.0) == expected)
        #expect(Bartender7Values.date("2026-09-21T14:13:20Z") == expected)
    }

    // MARK: Review follow-ups

    @Test("A cleared Hidden shortcut wins over its older recorder and the pointer shortcut imports separately")
    func shortcutPrecedence() throws {
        let domain: [String: Any] = [
            "hotkey": ["keyCode": 3, "modifierFlags": 1 << 20],
            "KeyboardShortcuts_showHiddenItems": false,
            "KeyboardShortcuts_showBartenderBarAtMouse": #"{"carbonKeyCode":11,"carbonModifiers":256}"#,
        ]
        let shortcuts = Bartender7Shortcuts(domain: domain, knownBundleIDs: [])
        #expect(shortcuts.actions[HotkeyAction.toggleHiddenSection.rawValue] == nil)
        #expect(shortcuts.actions[HotkeyAction.enableThawBar.rawValue] == nil)
        let data = try #require(shortcuts.actions[HotkeyAction.toggleThawBarAtPointer.rawValue])
        let binding = try JSONDecoder().decode(KeyCombination.self, from: data)
        #expect(binding.key.rawValue == 11 && binding.modifiers == .command)
        #expect(shortcuts.report.outcome(for: "KeyboardShortcuts_showBartenderBarAtMouse")?.isImported == true)
    }

    @Test("Clearing the imported pointer shortcut preserves the persistent Bar toggle")
    func clearPointerShortcut() throws {
        let pointer = HotkeyAction.toggleThawBarAtPointer.rawValue
        let display = HotkeyAction.enableThawBar.rawValue
        var base = Bartender7ProfileTemplate.defaultBase
        base.hotkeys = [pointer: Data("[3,8]".utf8), display: Data("[4,8]".utf8)]
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain["KeyboardShortcuts_showBartenderBarAtMouse"] = false
        let result = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base))
        let profile = try #require(result.bundle.entries.first?.profile)
        let merged = ProfileHotkeyMerge.merged(current: base.hotkeys, profile: profile.hotkeys, knownActions: profile.hotkeyActions)
        #expect(merged[pointer] == nil && merged[display] == base.hotkeys[display])
    }

    @Test("An occupied pointer shortcut is reported and leaves the previous binding intact", arguments: HotkeyOwner.Kind.allCases)
    func takenPointerShortcut(_ kind: HotkeyOwner.Kind) throws {
        let key = "KeyboardShortcuts_showBartenderBarAtMouse"
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain[key] = #"{"carbonKeyCode":11,"carbonModifiers":256}"#
        let pointer = HotkeyAction.toggleThawBarAtPointer.rawValue
        var base = Bartender7ProfileTemplate.defaultBase
        base.hotkeys[pointer] = Data("[3,8]".utf8)
        let holder = HotkeyOwner(kind: kind, id: "saved")
        let binding = KeyCombination(key: .b, modifiers: .command)
        let result = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(base: base, savedShortcuts: [holder: binding]))
        #expect(result.report.outcome(for: key) == .notImported(reason: .shortcutTaken))
        #expect(result.bundle.entries.first?.profile.hotkeys[pointer] == base.hotkeys[pointer])
    }

    @Test("An incoming item changes key but still owns its old one when actions are registered")
    func changingItemKeepsPriorClaim() throws {
        let pointer = "KeyboardShortcuts_showBartenderBarAtMouse"
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain[pointer] = #"{"carbonKeyCode":11,"carbonModifiers":256}"#
        domain["KeyboardShortcuts_golden-gate-item-status:com.example.notes::Item-0"] = #"{"carbonKeyCode":38,"carbonModifiers":256}"#
        let holder = HotkeyOwner(kind: .item, id: "com.example.notes:Item-0")
        let binding = KeyCombination(key: .b, modifiers: .command)
        let result = try Bartender7Fixtures.makeImport(domain: domain, environment: .init(savedShortcuts: [holder: binding]))
        #expect(result.report.outcome(for: pointer) == .notImported(reason: .shortcutTaken))
    }

    @Test("A preset cannot consume an incoming item shortcut")
    func itemPrecedesPreset() throws {
        var domain = Bartender7Fixtures.presetDomain()
        let item = "KeyboardShortcuts_golden-gate-item-status:com.example.notes::Item-0"
        let preset = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"
        domain[item] = domain[preset]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.report.outcome(for: item)?.isImported == true)
        #expect(result.report.outcome(for: preset) == .notImported(reason: .shortcutTaken))
        #expect(result.bundle.entries.allSatisfy { $0.applyShortcut == nil })
    }

    @Test("A trigger-only import never claims to install a missing profile's shortcuts")
    func triggerOnlyHasNoShortcuts() throws {
        let pointer = "KeyboardShortcuts_showBartenderBarAtMouse"
        let result = try Bartender7Fixtures.makeImport(domain: [
            "GoldenGateTriggerDocument": Bartender7Fixtures.json(Bartender7Fixtures.triggerDocument),
            pointer: #"{"carbonKeyCode":11,"carbonModifiers":256}"#,
        ])
        #expect(result.bundle.entries.isEmpty && !result.triggers.isEmpty)
        #expect(result.report.outcome(for: pointer) == .notImported(reason: .noSavedLayout))
    }

    @Test("A pointer shortcut cannot duplicate Hidden or a preset in the same import")
    func importedPointerConflict() throws {
        let pointerKey = "KeyboardShortcuts_showBartenderBarAtMouse"
        let presetKey = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"
        let hiddenKey = "KeyboardShortcuts_showHiddenItems"
        let action = HotkeyAction.toggleThawBarAtPointer.rawValue
        var domain = Bartender7Fixtures.presetDomain()
        domain[pointerKey] = domain[presetKey]
        let preset = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(preset.bundle.entries.allSatisfy { $0.profile.hotkeys[action] != nil && $0.applyShortcut == nil })
        #expect(preset.report.outcome(for: presetKey) == .notImported(reason: .shortcutTaken))

        domain[hiddenKey] = domain[pointerKey]
        let hidden = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(hidden.report.outcome(for: pointerKey) == .notImported(reason: .shortcutTaken))
        #expect(hidden.report.outcome(for: hiddenKey)?.isImported == true)
        #expect(hidden.bundle.entries.allSatisfy { $0.profile.hotkeys[action] == nil })
    }

    @Test(
        "The empty-bar trigger sets both reveal switches; right-click has no match",
        arguments: [("click", true, false, true), ("hover", false, true, true), ("rightClick", true, true, false)]
    )
    func revealTrigger(tag: String, click: Bool, hover: Bool, imported: Bool) {
        let settings = Bartender7Settings(domain: ["MouseOverMenuBarTogglesBartender": true, "GoldenGateEmptyMenuBarTrigger": [tag: [String: Any]()]])
        #expect(settings.general.showOnClick == click)
        #expect(settings.general.showOnHover == hover)
        #expect(settings.report.outcome(for: "GoldenGateEmptyMenuBarTrigger")?.isImported == imported)
    }

    @Test("An older app trigger with another condition is not imported, and repeated targets collapse")
    func legacyTriggerStrictness() throws {
        let triggers: [String: Any] = [
            "Mixed": ["name": "App and battery", "type": ["App", "Battery"],
                      "triggerSpecificDict": ["App-BundleID": "com.apple.Music", "App-When": "Running"],
                      "menuBarItemsToActivate": ["com.apple.controlcenter-Sound": "Sound"]] as [String: Any],
            "Twice": ["name": "Twice", "type": ["App"],
                      "triggerSpecificDict": ["App-BundleID": "com.apple.Music", "App-When": "Running"],
                      "menuBarItemsToActivate": ["com.apple.controlcenter-Sound": "Sound", "com.apple.controlcenter-Volume": "Volume"]] as [String: Any],
        ]
        var reader = Bartender7TriggerReader(knownBundleIDs: [], appName: { _ in "Music" })
        reader.read(domain: ["TriggerSettings": triggers])
        #expect(reader.report.outcome(for: "App and battery (App, Battery)") == .notImported(reason: Bartender7ImportReason.triggerKind))
        #expect(reader.drafts.count == 1)
        guard case let .showItems(targets) = reader.drafts.first?.action else {
            Issue.record("Expected a show-items rule")
            return
        }
        #expect(targets.count == 1)
    }

    @Test("The top-level shape and pill keys shape an older style")
    func legacyShapeKeys() throws {
        let style = #"{"colors":[{"color":{"red":0,"green":0,"blue":0,"alpha":0.5},"location":0}],"shape":"bar"}"#
        let styling = try #require(Bartender7Styling.read(domain: ["MenuBarStyle": style, "SeperatePills": true]).styling)
        #expect(styling.separatesPills)
        let rounded = try #require(Bartender7Styling.read(domain: ["MenuBarStyle": style, "MenuBarShape": "rounded"]).styling)
        #expect(rounded.isRounded)
    }
}
