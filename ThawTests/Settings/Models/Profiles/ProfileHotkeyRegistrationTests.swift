//
//  ProfileHotkeyRegistrationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawUI

/// No Carbon calls. Like the system registry, this refuses a chord that hasn't been released.
@MainActor
private final class ProfileShortcutRegistry: HotkeyRegistering {
    private var nextID: UInt32 = 0
    private(set) var held = [UInt32: KeyCombination]()
    var unavailable = Set<KeyCombination>()

    func register(hotkey: Hotkey, eventKind: HotkeyRegistry.EventKind, handler: @escaping () -> Void) -> UInt32? {
        guard let chord = hotkey.keyCombination, !held.values.contains(chord), !unavailable.contains(chord) else { return nil }
        nextID += 1
        held[nextID] = chord
        return nextID
    }

    func whenDropped(_ id: UInt32, _ action: @escaping () -> Void) {}

    func unregister(_ id: UInt32) {
        held[id] = nil
    }
}

@MainActor
@Suite("Profile shortcut registration", .serialized, .scratchDefaults)
struct ProfileHotkeyRegistrationTests {
    private let first = KeyCombination(key: .a, modifiers: .control)
    private let second = KeyCombination(key: .b, modifiers: .control)
    private let third = KeyCombination(key: .h, modifiers: .control)
    private let search = HotkeyAction.searchMenuBarItems.rawValue
    private let zen = HotkeyAction.toggleZenMode.rawValue
    private let hidden = HotkeyAction.toggleHiddenSection.rawValue

    @MainActor
    private struct Fixture {
        let state = AppState()
        let registry = ProfileShortcutRegistry()

        var settings: HotkeysSettings { state.settings.hotkeys }
        var menu: MenuBarManager { state.menuBarManager }

        init() {
            settings.performSetup(with: state, registry: registry)
            menu.appState = state
        }

        func apply(_ actions: [String: KeyCombination], items: [String: KeyCombination] = [:]) throws {
            var profile = try JSONDecoder().decode(Profile.self, from: Data(#"{"name":"Work"}"#.utf8))
            profile.hotkeyActions = ProfileHotkeyMerge.currentActions
            profile.hotkeys = try actions.mapValues { try JSONEncoder().encode($0) }
            profile.menuBarLayout.itemHotkeys = try items.mapValues { try JSONEncoder().encode($0) }
            ProfileHotkeyMerge.apply(profile, to: settings, items: menu)
        }
    }

    @Test("A disappearing item gives its shortcut to Search, and Search can pass it back")
    func itemToAction() throws {
        let rig = Fixture()
        try rig.apply([:], items: ["A": first])
        let item = try #require(rig.menu.itemHotkeys["A"])
        try #require(item.isEnabled)

        try rig.apply([search: first])
        let action = try #require(rig.settings.hotkey(withAction: .searchMenuBarItems))
        #expect(action.isEnabled)
        #expect(!item.isEnabled)
        #expect(rig.menu.hotkeyItemMap[ObjectIdentifier(item)] == nil)
        #expect(rig.menu.itemHotkeys["A"] == nil)
        #expect(HotkeyBindingStore.items.rawBindings().isEmpty)

        try rig.apply([:], items: ["B": first])
        #expect(!action.isEnabled)
        let replacement = try #require(rig.menu.itemHotkeys["B"])
        #expect(replacement.isEnabled)
        #expect(rig.menu.hotkeyItemMap[ObjectIdentifier(replacement)] == "B")
        #expect(HotkeyBindingStore.actions.rawBindings().isEmpty)
    }

    @Test("Search and Zen swap without losing the escape route, then trade with an existing item")
    func swapAndCycle() throws {
        let rig = Fixture()
        try rig.apply([search: first, zen: second], items: ["A": third])
        let action = try #require(rig.settings.hotkey(withAction: .searchMenuBarItems))
        let escape = try #require(rig.settings.hotkey(withAction: .toggleZenMode))
        let item = try #require(rig.menu.itemHotkeys["A"])

        try rig.apply([search: second, zen: first], items: ["A": third])
        #expect(action.isEnabled && action.keyCombination == second)
        #expect(MenuBarManager.canExitZen(using: escape) && escape.keyCombination == first)

        try rig.apply([search: first, zen: third], items: ["A": second])
        #expect(action.isEnabled && action.keyCombination == first)
        #expect(MenuBarManager.canExitZen(using: escape) && escape.keyCombination == third)
        #expect(item.isEnabled && item.keyCombination == second)
        #expect(rig.menu.hotkeyItemMap[ObjectIdentifier(item)] == "A")
        #expect(rig.registry.held.count == 3)
    }

    @Test("Two items can exchange chords while an unchanged action keeps its registration")
    func itemSwap() throws {
        let rig = Fixture()
        try rig.apply([zen: third], items: ["A": first, "B": second])
        let original = try #require(rig.registry.held.first { $0.value == third }?.key)
        try rig.apply([zen: third], items: ["A": second, "B": first])
        #expect(rig.registry.held[original] == third)
        #expect(rig.menu.itemHotkeys["A"]?.isEnabled == true)
        #expect(rig.menu.itemHotkeys["B"]?.isEnabled == true)
        #expect(rig.menu.itemHotkeys["A"]?.keyCombination == second)
        #expect(rig.menu.itemHotkeys["B"]?.keyCombination == first)
    }

    @Test("An unclaimable Zen shortcut stays saved and cannot replace the icon. Reapplying retries it")
    func refusal() throws {
        let rig = Fixture()
        rig.registry.unavailable.insert(second)
        try rig.apply([search: first, zen: second])
        let escape = try #require(rig.settings.hotkey(withAction: .toggleZenMode))
        #expect(!MenuBarManager.canExitZen(using: escape))
        #expect(escape.isInactive)
        let saved = try #require(HotkeyBindingStore.actions.rawBindings()[zen])
        #expect(try HotkeyBindingStore.combination(from: saved) == second)

        rig.registry.unavailable.remove(second)
        try rig.apply([search: first, zen: second])
        #expect(MenuBarManager.canExitZen(using: escape))
    }

    @Test("An older profile leaves other actions and unreadable item shortcuts registered")
    func preserved() throws {
        let rig = Fixture()
        try rig.apply([zen: first], items: ["A": second])
        let original = rig.registry.held
        var profile = try JSONDecoder().decode(Profile.self, from: Data(#"{"name":"Old"}"#.utf8))
        profile.hotkeys = [search: try JSONEncoder().encode(second)]
        profile.menuBarLayout.itemHotkeys = ["A": Data([0])]
        ProfileHotkeyMerge.apply(profile, to: rig.settings, items: rig.menu)
        #expect(rig.registry.held == original)
        #expect(rig.settings.hotkey(withAction: .searchMenuBarItems)?.isInactive == true)
        #expect(rig.menu.itemHotkeys["A"]?.isEnabled == true)

        profile.menuBarLayout.itemHotkeys = [:]
        ProfileHotkeyMerge.apply(profile, to: rig.settings, items: rig.menu)
        #expect(rig.settings.hotkey(withAction: .searchMenuBarItems)?.isEnabled == true)
        #expect(rig.menu.itemHotkeys["A"] == nil)
    }

    @Test("A disabled section and a recording stay silent until resumed, even when a profile assigns new chords")
    func inactiveOwners() throws {
        let rig = Fixture()
        let section = try #require(rig.settings.hotkey(withAction: .toggleHiddenSection))
        let escape = try #require(rig.settings.hotkey(withAction: .toggleZenMode))
        try rig.apply([zen: first])
        section.disable()
        escape.setRecording(true)
        try rig.apply([hidden: first, zen: second])
        #expect(rig.registry.held.isEmpty)
        #expect(!section.isInactive)
        #expect(!MenuBarManager.canExitZen(using: escape))

        section.enable()
        escape.setRecording(false)
        #expect(section.isEnabled && section.keyCombination == first)
        #expect(MenuBarManager.canExitZen(using: escape) && escape.keyCombination == second)
    }

    @Test("An interrupted Settings recording releases its pause without undoing a section switch")
    func remoteRecording() throws {
        let rig = Fixture()
        let relay = SettingsHotkeysRelay(app: .live(rig.state))
        let section = try #require(rig.settings.hotkey(withAction: .toggleHiddenSection))
        let escape = try #require(rig.settings.hotkey(withAction: .toggleZenMode))
        try rig.apply([hidden: first, zen: second])
        for target in [hidden, zen] {
            relay.setRecording(.init(target: .init(kind: .action, id: target), isRecording: true))
        }
        section.disable()
        try rig.apply([hidden: second, zen: first])
        #expect(rig.registry.held.isEmpty)
        relay.processEnded()
        #expect(!section.isEnabled)
        #expect(MenuBarManager.canExitZen(using: escape) && escape.keyCombination == first)
    }

    @Test("A value written by a newer build keeps its saved format and live registration")
    func unknownValues() throws {
        let rig = Fixture()
        try rig.apply([zen: first], items: ["A": second])
        let original = rig.registry.held
        Defaults.store.set([zen: 7], forKey: Defaults.Key.hotkeys.rawValue)
        Defaults.store.set(["A": 8], forKey: Defaults.Key.menuBarItemHotkeys.rawValue)
        try rig.apply([zen: third])
        #expect(rig.registry.held == original)
        #expect(Defaults.dictionary(forKey: .hotkeys)?[zen] as? Int == 7)
        #expect(Defaults.dictionary(forKey: .menuBarItemHotkeys)?["A"] as? Int == 8)
    }
}
