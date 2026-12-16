//
//  ProfileGapsTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Carbon.HIToolbox
import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

@Suite("Profile shortcuts merge")
struct ProfileHotkeyMergeTests {
    private let a = Data("a".utf8)
    private let b = Data("b".utf8)
    private let c = Data("c".utf8)

    @Test("A profile sets and clears the shortcuts it knew, and leaves newer actions alone")
    func knownActions() {
        let merged = ProfileHotkeyMerge.merged(
            current: ["old": a, "cleared": b, "newer": c],
            profile: ["old": b],
            knownActions: ["old", "cleared"]
        )
        #expect(merged == ["old": b, "newer": c])
    }

    @Test("An older profile only sets the shortcuts it stores")
    func olderProfile() {
        let merged = ProfileHotkeyMerge.merged(current: ["kept": a, "set": b], profile: ["set": c], knownActions: nil)
        #expect(merged == ["kept": a, "set": c])
    }

    @Test("Malformed bindings preserve a previous shortcut while explicit null clears it")
    func invalidAndCleared() {
        let merged = ProfileHotkeyMerge.validated(
            current: ["malformed": a, "cleared": b],
            profile: ["malformed": Data([0]), "cleared": Data("null".utf8), "invalidNew": Data([1])],
            scope: ["malformed", "cleared", "invalidNew"]
        )
        #expect(merged.bindings == ["malformed": a])
        #expect(merged.unreadable == ["malformed", "invalidNew"])
    }
}

@Suite("Profile file compatibility", .windowsOffDesktop)
struct ProfileFileCompatibilityTests {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static func decode(_ json: String) throws -> Profile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Profile.self, from: Data(json.utf8))
    }

    private static func encode(_ profile: Profile) throws -> String {
        try String(decoding: encoder.encode(profile), as: UTF8.self)
    }

    @Test("A profile from an older build has no shortcut actions and no stored Always Hidden switch")
    func olderProfile() throws {
        let profile = try Self.decode(#"{"name": "Old", "advancedSettings": {"showMenuBarTooltips": true}}"#)
        #expect(profile.hotkeyActions == nil)
        #expect(!profile.storesAlwaysHiddenSection)
    }

    /// Profiles never held the notch overflow choice, which was removed (#510); a file that carries it anyway reads the same.
    @Test("A profile carrying the removed notch overflow key reads as one without it")
    func removedNotchOverflowKey() throws {
        let sorted = JSONEncoder()
        sorted.outputFormatting = .sortedKeys
        let stray = try Self.decode(#"{"name": "P", "generalSettings": {"useIceBar": true, "useThawBarOnNotchOverflow": false}}"#)
        let plain = try Self.decode(#"{"name": "P", "generalSettings": {"useIceBar": true}}"#)
        #expect(!Defaults.DefaultValue.useThawBar, "the fixture's known field must differ from its default")
        #expect(stray.generalSettings.useThawBar, "the known field beside the stray key was read")
        #expect(try sorted.encode(stray.generalSettings) == sorted.encode(plain.generalSettings))
    }

    @Test("A profile that stores the switch says so, and rewrites keep the fact")
    func storedSwitch() throws {
        let profile = try Self.decode(
            #"{"name": "New", "storesAlwaysHiddenSection": true, "advancedSettings": {"enableAlwaysHiddenSection": false}, "hotkeyActions": ["a"]}"#
        )
        #expect(profile.storesAlwaysHiddenSection)
        #expect(profile.hotkeyActions == ["a"])
        let json = try Self.encode(profile)
        #expect(json.contains("hotkeyActions"))
        try Self.rewritesKeep(json: json, expected: true)
    }

    @Test("A profile from a released build, which holds the switch without saying it stores it, still only turns Always Hidden on")
    func releasedBuildProfileOnlyTurnsOn() throws {
        let profile = try Self.decode(#"{"name": "Released", "advancedSettings": {"enableAlwaysHiddenSection": false}}"#)
        #expect(!profile.storesAlwaysHiddenSection)

        var current = AdvancedSettingsSnapshot.defaults
        current.enableAlwaysHiddenSection = true
        let applied = profile.advancedSettings.merged(onto: current, storesAlwaysHiddenSection: profile.storesAlwaysHiddenSection)
        #expect(applied.enableAlwaysHiddenSection, "applying it leaves Always Hidden on, as released builds do")

        try Self.rewritesKeep(json: Self.encode(profile), expected: false)
    }

    @Test("A profile that says it stores the switch turns Always Hidden off")
    func markedProfileTurnsOff() throws {
        let profile = try Self.decode(#"{"name": "New", "storesAlwaysHiddenSection": true, "advancedSettings": {"enableAlwaysHiddenSection": false}}"#)
        var current = AdvancedSettingsSnapshot.defaults
        current.enableAlwaysHiddenSection = true
        let applied = profile.advancedSettings.merged(onto: current, storesAlwaysHiddenSection: profile.storesAlwaysHiddenSection)
        #expect(!applied.enableAlwaysHiddenSection)
    }

    @Test("A rewritten old profile still only turns Always Hidden on")
    func renamedOldProfileKeepsTheFact() throws {
        let profile = try Self.decode(#"{"name": "Old", "advancedSettings": {"showMenuBarTooltips": true}}"#)
        #expect(!profile.storesAlwaysHiddenSection)

        let json = try Self.encode(profile)
        try Self.rewritesKeep(json: json, expected: false)
    }

    /// Re-encoding a profile must not change whether its file stores the switch.
    private static func rewritesKeep(json: String, expected: Bool) throws {
        let reread = try Self.decode(json)
        #expect(reread.storesAlwaysHiddenSection == expected)
        // The advanced settings the rewritten file holds must not say otherwise.
        if expected {
            let data = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            let advanced = data?["advancedSettings"] as? [String: Any]
            #expect(advanced?["enableAlwaysHiddenSection"] != nil)
        }
    }

    @Test("An export from an older build, without apply shortcuts, still reads")
    func olderExport() throws {
        let bundle = try JSONDecoder().decode(
            ProfileExportBundle.self,
            from: Data(#"{"version": 1, "entries": [{"profile": {"name": "Old"}}]}"#.utf8)
        )
        #expect(bundle.entries.first?.applyShortcut == nil)
    }
}

@MainActor
@Suite("Profile export and apply shortcuts", .serialized, .scratchDefaults)
struct ProfileExportTests {
    private nonisolated static func refuse(_: UInt32, _: UInt32, _: EventHotKeyID) -> (OSStatus, EventHotKeyRef?) {
        (OSStatus(eventHotKeyExistsErr), nil)
    }

    private static func profile(named name: String) throws -> Profile {
        try JSONDecoder().decode(Profile.self, from: Data(#"{"name": "\#(name)"}"#.utf8))
    }

    @Test("Export All names the profiles it couldn't read instead of dropping them silently")
    func unreadableProfiles() throws {
        let good = try Self.profile(named: "Good")
        let metadata = [
            ProfileMetadata(id: good.id, name: "Good", createdAt: .now, modifiedAt: .now),
            ProfileMetadata(id: UUID(), name: "Broken", createdAt: .now, modifiedAt: .now),
        ]
        let all = ProfileExportBuilder.all(metadata) { id in
            guard id == good.id else { throw CocoaError(.fileReadCorruptFile) }
            return good
        }
        #expect(all.bundle.entries.map(\.profile.name) == ["Good"])
        #expect(all.unreadableNames == ["Broken"])
    }

    @Test("An export carries the profile's apply shortcut")
    func exportCarriesShortcut() throws {
        let profile = try Self.profile(named: "P")
        let shortcut = Data("⌃⌥1".utf8)
        Defaults.set([profile.id.uuidString: shortcut], forKey: .profileHotkeys)
        let entry = ProfileExportBuilder.entry(for: profile, meta: nil)
        #expect(entry.applyShortcut == shortcut)
    }

    /// JSON whitespace and key ordering do not turn one shortcut into two distinct bindings.
    @Test("An imported shortcut conflicts with an equivalent differently encoded binding")
    func equivalentShortcutEncoding() throws {
        let combination = KeyCombination(key: .a, modifiers: [.command, .option])
        let original = try JSONEncoder().encode(combination)
        let json = try JSONSerialization.jsonObject(with: original)
        let reformatted = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        #expect(original != reformatted)
        #expect(try HotkeyBindingStore.combination(from: original) == HotkeyBindingStore.combination(from: reformatted))
        let shortcuts = ProfileApplyShortcuts()
        let first = UUID()
        let second = UUID()
        #expect(shortcuts.adopt(original, for: first))
        #expect(!shortcuts.adopt(reformatted, for: second))
        #expect(shortcuts.shortcut(for: second) == nil)
    }

    @Test("An imported shortcut is kept unless another profile or an action already uses it")
    func adoptingShortcuts() throws {
        let shortcuts = ProfileApplyShortcuts()
        let first = UUID()
        let second = UUID()
        let shortcut = try JSONEncoder().encode(KeyCombination(key: .a, modifiers: [.command, .option]))
        let actionHeld = try JSONEncoder().encode(KeyCombination(key: KeyCode(rawValue: 0x6A), modifiers: [.command, .option]))
        let actions = [HotkeyAction.toggleHiddenSection.rawValue: actionHeld]
        HotkeyBindingStore.actions.setRawBindings(actions)
        Defaults.store.set(["future": 7], forKey: Defaults.Key.profileHotkeys.rawValue)
        #expect(shortcuts.adopt(shortcut, for: first))
        #expect(!shortcuts.adopt(shortcut, for: second), "one shortcut applies one profile")
        #expect(!shortcuts.adopt(actionHeld, for: second), "nor one an action uses (HK-017)")
        #expect(HotkeyBindingStore.actions.rawBindings() == actions, "and the action keeps it")
        #expect(!shortcuts.adopt(nil, for: second))
        #expect(!shortcuts.adopt(Data([1]), for: second))
        #expect(!shortcuts.adopt(Data("null".utf8), for: second))
        #expect(Defaults.dictionary(forKey: .profileHotkeys)?["future"] as? Int == 7)
        #expect(shortcuts.shortcut(for: first) == shortcut)
        #expect(shortcuts.shortcut(for: second) == nil)
    }

    /// #526: what an import's preview calls imported is what the write keeps. The reader reads the saved shortcuts itself.
    /// First an action holds the Work preset's and the Home preset's is free; then the two share one free shortcut.
    @Test("An import keeps exactly the preset shortcuts its preview calls imported")
    func previewMatchesWrite() throws {
        let home = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000001"
        let work = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"
        var held = Bartender7Fixtures.presetDomain()
        held[home] = #"{"carbonKeyCode":19,"carbonModifiers":2304}"#
        let workShortcut = try #require(try Bartender7Fixtures.makeImport(domain: held).bundle.entries[1].applyShortcut)
        let workCombination = try #require(try HotkeyBindingStore.combination(from: workShortcut))
        try HotkeyBindingStore.actions.set(workCombination, for: HotkeyAction.toggleHiddenSection.rawValue)
        var shared = held
        shared[home] = #"{"carbonKeyCode":20,"carbonModifiers":2304}"# // free: not the action's, nor the first Home's
        shared[work] = shared[home]
        for domain in [held, shared] {
            try ProfileTestDirectory.withManager(seeding: []) { manager, tmp in
                let file = tmp.appending(path: "Bartender.plist")
                try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0).write(to: file)

                let result = try MenuBarAppImportReader.read(file: file, as: .bartender7, base: nil)
                try manager.importProfile(fromContents: result.exportData())

                #expect(result.report.outcome(for: home)?.isImported == true)
                #expect(result.report.outcome(for: work) == .notImported(reason: Bartender7ImportReason.shortcutTaken))
                for (subject, name) in [(home, "Home"), (work, "Work")] {
                    let id = try #require(manager.profiles.first { $0.name == name }?.id)
                    #expect(result.report.outcome(for: subject)?.isImported == (ProfileApplyShortcuts().shortcut(for: id) != nil), "\(name)")
                }
            }
        }
    }

    /// HK-021: an export deliberately carries a profile's shortcuts, so an import without them must not touch the person's own.
    @Test("Importing a profile without shortcuts leaves this Mac's shortcuts alone")
    func importWithoutShortcutsKeepsYours() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, tmp in
            let appState = AppState() // the manager holds it weakly
            try #require(appState.settings.hotkeys.registry as? HotkeyRegistry).carbonRegister = Self.refuse // Work's shortcut is never really registered
            manager.appState = appState
            let work = try #require(manager.profiles.first?.id)
            func encoded(_ key: KeyCode) throws -> Data {
                try JSONEncoder().encode(KeyCombination(key: key, modifiers: [.command, .option, .control]))
            }
            HotkeyBindingStore.actions.setRawBindings([HotkeyAction.toggleHiddenSection.rawValue: try encoded(.a)])
            HotkeyBindingStore.items.setRawBindings(["com.example.app:Item": try encoded(.b)])
            HotkeyBindingStore.notch.setRawBindings(["openTray": try encoded(KeyCode(rawValue: 0x6A))])
            HotkeyBindingStore.profiles.setRawBindings([work.uuidString: try encoded(KeyCode(rawValue: 0x6B))])
            let stores = [HotkeyBindingStore.actions, .items, .notch, .profiles]
            let before = stores.map { $0.rawBindings() }
            let bundle = try ProfileExportBundle(entries: [ProfileExportEntry(profile: Self.profile(named: "Plain"))])
            let file = tmp.appendingPathComponent("bundle.json")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(bundle).write(to: file)

            try manager.importProfile(from: file)

            #expect(manager.profiles.map(\.name) == ["Work", "Plain"])
            #expect(stores.map { $0.rawBindings() } == before, "no shortcut was added, changed or cleared")
        }
    }

    @Test("Importing a file restores its apply shortcut and puts it on the profile's live hotkey")
    func importRestoresShortcut() throws {
        try ProfileTestDirectory.withManager(seeding: []) { manager, tmp in
            let combination = KeyCombination(key: KeyCode(rawValue: 0x6A), modifiers: [.command, .option, .control, .shift])
            let shortcut = try JSONEncoder().encode(combination)
            // With an AppState the import's publish runs the hotkey rebuild, as it does in the app.
            let appState = AppState() // the manager holds it weakly
            try #require(appState.settings.hotkeys.registry as? HotkeyRegistry).carbonRegister = Self.refuse // no real hotkey; the combination stays loaded
            manager.appState = appState
            let bundle = try ProfileExportBundle(entries: [ProfileExportEntry(profile: Self.profile(named: "Imported"), applyShortcut: shortcut)])
            let file = tmp.appendingPathComponent("bundle.json")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(bundle).write(to: file)

            try manager.importProfile(from: file)

            let imported = try #require(manager.profiles.first { $0.name == "Imported" })
            #expect(ProfileApplyShortcuts().shortcut(for: imported.id) == shortcut)
            let hotkey = try #require(manager.profileHotkeys[imported.id], "the rebuild made a hotkey for the imported profile")
            defer { hotkey.keyCombination = nil }
            #expect(hotkey.keyCombination == combination, "and loaded the restored shortcut into it")
            #expect(manager.hotkeyProfileMap[ObjectIdentifier(hotkey)] == imported.id)
        }
    }

    @Test("The preview lists each part of the setup that differs, in order")
    func changedAreas() {
        let same = Data("x".utf8)
        let changes = ProfilePreviewChanges.changedAreas([
            .init(key: "area.appearance", label: "Appearance", current: same, profile: Data("y".utf8)),
            .init(key: "area.shortcuts", label: "Shortcuts", current: same, profile: same),
            .init(key: "area.names", label: "Item names", current: nil, profile: same),
        ])
        #expect(changes.map(\.label) == ["Appearance", "Item names"])
    }

    /// A stored display entry and the same inherited template produce the same live settings.
    @Test("Profile preview ignores equivalent explicit and inherited display settings", arguments: [false, true])
    func equivalentDisplaySettings(storedInProfile: Bool) throws {
        let appState = AppState()
        var profile = try Self.profile(named: "P")
        let template = DisplayThawBarConfiguration.defaultConfiguration.withUseThawBar(true)
        let display = appState.settings.displaySettings
        display.globalConfiguration = template
        profile.globalDisplayConfiguration = template
        display.configurations = storedInProfile ? [:] : ["DISPLAY": template]
        profile.displayConfigurations = storedInProfile ? ["DISPLAY": template] : [:]

        let keys = ProfilePreviewChanges.settingChanges(of: profile, appState: appState).map(\.key)

        #expect(!keys.contains("area.thawBarDisplays"))
    }

    /// Different templates need no display warning when the explicit entry keeps that display unchanged.
    @Test("Profile preview compares each display using its own template")
    func differentTemplatesKeepAnEquivalentDisplay() throws {
        let appState = AppState()
        var profile = try Self.profile(named: "P")
        let current = DisplayThawBarConfiguration.defaultConfiguration.withUseThawBar(true)
        appState.settings.displaySettings.globalConfiguration = current
        appState.settings.displaySettings.configurations = [:]
        profile.globalDisplayConfiguration = current.withUseThawBar(false)
        profile.displayConfigurations = ["DISPLAY": current]

        let keys = ProfilePreviewChanges.settingChanges(of: profile, appState: appState).map(\.key)

        #expect(!keys.contains("area.thawBarDisplays"))
        #expect(keys.contains("area.thawBarTemplate"))
    }

    /// Adding an override or removing one still warns when the display's effective value changes.
    @Test("Profile preview reports changed display settings", arguments: [false, true])
    func changedDisplaySettings(storedInProfile: Bool) throws {
        let appState = AppState()
        var profile = try Self.profile(named: "P")
        let template = DisplayThawBarConfiguration.defaultConfiguration
        let override = template.withItemSpacingOffset(4)
        let display = appState.settings.displaySettings
        display.globalConfiguration = template
        profile.globalDisplayConfiguration = template
        display.configurations = storedInProfile ? [:] : ["DISPLAY": override]
        profile.displayConfigurations = storedInProfile ? ["DISPLAY": override] : [:]

        let keys = ProfilePreviewChanges.settingChanges(of: profile, appState: appState).map(\.key)

        #expect(keys.contains("area.thawBarDisplays"))
    }

    @Test("The preview builds its list from the app's state: a part that differs from the profile is listed, one that matches is not")
    func settingChangesFollowTheApp() throws {
        let appState = AppState()
        let profile = try Self.profile(named: "P")
        let labels = { ProfilePreviewChanges.settingChanges(of: profile, appState: appState).map(\.label) }
        let itemNames = String(localized: "Item names")

        Defaults.set([String: String](), forKey: .menuBarItemCustomNames)
        #expect(!labels().contains(itemNames), "the profile and the app both have no custom names")

        Defaults.set(["com.example.App": "Renamed"], forKey: .menuBarItemCustomNames)
        #expect(labels().contains(itemNames), "the app has a name the profile does not")
    }
}
