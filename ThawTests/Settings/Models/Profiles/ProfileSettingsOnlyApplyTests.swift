//
//  ProfileSettingsOnlyApplyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

/// A profile whose arrangement is already in place changes only settings, so it needs no layout engine (PRF-019).
/// ProfileManagerApplyTests.applyRestoresSnapshot keeps main's arrangement fixture, which the preflight refuses.
@MainActor
@Suite("Profile apply: settings only", .serialized, .scratchDefaults, .barReadable)
struct ProfileSettingsOnlyApplyTests {
    private static let combination = KeyCombination(key: KeyCode(rawValue: 0x6A), modifiers: [.command, .option, .control, .shift])

    @Test("A settings-only apply restores the profile's settings, hotkeys, displays and names, and fully applies")
    func settingsOnlyApplyRestoresSnapshot() async throws {
        let tmp = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: tmp) }
        let manager = ProfileManager(profilesDirectory: tmp)
        let appState = AppState()
        let offset = (DisplaySettingsManager.currentSystemSpacing() ?? 16) - 16
        try #require(appState.spacingManager.isOnDisk(offset: offset), "spacing and padding on disk differ, so an apply would rewrite them")
        appState.spacingManager.offset = offset
        appState.spacingManager.spacingApplyMode = .writeOnly
        let actions = HotkeyAction.settingsActions
        try #require(actions.count >= 2)

        appState.settings.visibility.showOnHover = !Defaults.DefaultValue.showOnHover
        let id = try manager.saveProfile(name: "Work", from: appState)
        appState.settings.visibility.showOnHover = Defaults.DefaultValue.showOnHover
        appState.settings.hotkeys.hotkey(withAction: actions[1])?.keyCombination = Self.combination
        let saved = try JSONEncoder().encode(Self.combination)
        let item = "com.example:item"
        Defaults.store.set([actions[1].rawValue: saved, "unreadable": 7] as [String: Any], forKey: Defaults.Key.hotkeys.rawValue)
        Defaults.store.set([item: saved, "com.example:remove": saved, "unreadable": 7] as [String: Any], forKey: Defaults.Key.menuBarItemHotkeys.rawValue)

        var profile = try manager.loadProfile(id: id)
        profile.hotkeys = try [
            actions[0].rawValue: JSONEncoder().encode(Self.combination),
            actions[1].rawValue: Data("not a key combination".utf8),
        ]
        let global = DisplayThawBarConfiguration.defaultConfiguration.withGridColumns(7)
        profile.globalDisplayConfiguration = global
        profile.displayConfigurations = ["DISPLAY": .defaultConfiguration.withUseThawBar(true)]
        profile.menuBarLayout.customNames = ["com.example:item": "Example"]
        profile.menuBarLayout.itemHotkeys = [item: Data([1, 2]), "com.example:add": saved]
        let placement = try #require(profile.menuBarLayout.newItemsPlacement)

        manager.applyProfile(profile, to: appState, relaunchesApps: false)
        let task = try #require(manager.layoutTask)
        #expect(manager.layoutTaskProfileID == id)
        let result = await task.value
        defer {
            for action in actions.prefix(2) {
                appState.settings.hotkeys.hotkey(withAction: action)?.keyCombination = nil
            }
        }

        #expect(appState.settings.visibility.showOnHover == !Defaults.DefaultValue.showOnHover)
        #expect(appState.settings.hotkeys.hotkey(withAction: actions[0])?.keyCombination == Self.combination)
        #expect(
            appState.settings.hotkeys.hotkey(withAction: actions[1])?.keyCombination == Self.combination,
            "a binding that cannot be decoded leaves the current one"
        )
        #expect(appState.settings.displaySettings.globalConfiguration == global)
        #expect(appState.settings.displaySettings.configurations == profile.displayConfigurations)
        #expect(Defaults.dictionary(forKey: .menuBarItemCustomNames) as? [String: String] == ["com.example:item": "Example"])
        #expect(HotkeyBindingStore.actions.rawBindings()[actions[1].rawValue] == saved)
        #expect(HotkeyBindingStore.items.rawBindings() == [item: saved, "com.example:add": saved])
        #expect(Defaults.dictionary(forKey: .hotkeys)?["unreadable"] as? Int == 7)
        #expect(Defaults.dictionary(forKey: .menuBarItemHotkeys)?["unreadable"] as? Int == 7)
        #expect(appState.itemManager.newItemsPlacement == placement)
        #expect(result.layout == .notRequested && result.fullyApplied)
        #expect(manager.layoutTask == nil)
    }
}
