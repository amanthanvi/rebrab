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

    @Test("Only app-running triggers that show items carry over, and they arrive switched off")
    func triggers() throws {
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain["GoldenGateTriggerDocument"] = Bartender7Fixtures.json(Bartender7Fixtures.triggerDocument)
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        let sound = "com.apple.MenuBarAgent:com.apple.menuextra.sound"

        #expect(result.triggers.map(\.appBundleID) == ["com.apple.Music", "com.apple.Music", "com.apple.Music", "com.apple.TV"])
        #expect(result.triggers.allSatisfy { !$0.isEnabled })
        #expect(result.triggers[0].targets == [.init(id: sound, name: "Sound")])
        #expect(result.triggers[1].targets == [.init(id: sound, name: "Sound")])

        let report = result.report
        #expect(report.outcome(for: "Battery on half charge (Battery)") == .notImported(reason: Bartender7ImportReason.triggerKind))
        #expect(report.outcome(for: "Work preset at nine") == .notImported(reason: Bartender7ImportReason.triggerProfile))
        #expect(report.outcome(for: "Low battery") == .notImported(reason: Bartender7ImportReason.triggerKind))
        #expect(report.outcome(for: "Switch at work") == .notImported(reason: Bartender7ImportReason.triggerProfile))
        #expect(report.outcome(for: "Sound with Music") == .imported(note: Bartender7ImportReason.triggerReview))
    }

    @Test("A trigger draft encodes with the Triggers module's field names")
    func triggerDraftShape() throws {
        let draft = Bartender7TriggerDraft(appBundleID: "com.apple.Music", appName: "Music", targets: [.init(id: "a:b", name: "B")])
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        #expect(Set(object.keys) == ["id", "appBundleID", "appName", "targets", "isEnabled"])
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
        #expect(report.outcome(for: "hotkeyKeyboardNav") == .notImported(reason: Bartender7ImportReason.noEquivalent))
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

    @Test("A cleared Bartender 7 shortcut wins over an older recorder's one, and the bar-at-pointer shortcut has no match")
    func shortcutPrecedence() {
        let domain: [String: Any] = [
            "hotkey": ["keyCode": 3, "modifierFlags": 1 << 20],
            "KeyboardShortcuts_showHiddenItems": false,
            "KeyboardShortcuts_showBartenderBarAtMouse": #"{"carbonKeyCode":11,"carbonModifiers":256}"#,
        ]
        let shortcuts = Bartender7Shortcuts(domain: domain, knownBundleIDs: [])
        #expect(shortcuts.actions[HotkeyAction.toggleHiddenSection.rawValue] == nil)
        #expect(shortcuts.actions[HotkeyAction.enableThawBar.rawValue] == nil)
        #expect(shortcuts.report.outcome(for: "KeyboardShortcuts_showBartenderBarAtMouse")
            == .notImported(reason: Bartender7ImportReason.noEquivalent))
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
        #expect(reader.drafts.first?.targets.count == 1)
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
