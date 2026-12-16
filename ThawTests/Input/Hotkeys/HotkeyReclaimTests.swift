//
//  HotkeyReclaimTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Carbon.HIToolbox
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

/// A shortcut macOS won't give back after a menu stops reading as registered, and its row says it isn't active (#334).
/// These claim a real combination that no other test uses; the refused reclaim is a stand-in for Carbon.
@MainActor
@Suite("Hotkey reclaim after a menu", .serialized)
struct HotkeyReclaimTests {
    /// ⌃⌥⇧⌘F18.
    private static let combination = KeyCombination(key: KeyCode(rawValue: 0x4F), modifiers: [.command, .option, .control, .shift])

    /// Carbon's answer for a combination it won't give.
    private nonisolated static func refuse(_: UInt32, _: UInt32, _: EventHotKeyID) -> (OSStatus, EventHotKeyRef?) {
        (OSStatus(eventHotKeyExistsErr), nil)
    }

    /// A hotkey registered in a fresh app state's registry.
    private func registered(_ appState: AppState) throws -> Hotkey {
        let hotkey = Hotkey(action: .toggleSwap, keyCombination: Self.combination)
        hotkey.performSetup(with: appState)
        try #require(hotkey.isEnabled)
        try #require(!hotkey.isInactive)
        return hotkey
    }

    @Test("A combination refused back after a menu leaves the hotkey not registered and inactive")
    func refusedReclaim() throws {
        let appState = AppState()
        let hotkey = try registered(appState)
        let registry = try #require(appState.settings.hotkeys.registry as? HotkeyRegistry)

        registry.releaseAll()
        registry.carbonRegister = Self.refuse
        registry.reclaimAll()

        #expect(!hotkey.isEnabled, "A dropped binding must not read as registered")
        #expect(hotkey.isInactive)
        #expect(HotkeyOwnerNames().note(for: hotkey, saved: [:]) == "This shortcut isn't active. Record it again.")
        hotkey.disable()
        #expect(!hotkey.isInactive, "Switched off on purpose, it isn't failed")
    }

    @Test("A reclaim that succeeds keeps the hotkey registered")
    func reclaimed() throws {
        let appState = AppState()
        let hotkey = try registered(appState)
        let registry = try #require(appState.settings.hotkeys.registry as? HotkeyRegistry)

        registry.releaseAll()
        let carbon = registry.carbonRegister
        registry.carbonRegister = { key, modifiers, id in
            Issue.record("The paused owner still holds this chord in the registry")
            return Self.refuse(key, modifiers, id)
        }
        let duplicate = Hotkey(action: .toggleZenMode, keyCombination: Self.combination)
        duplicate.performSetup(with: appState)
        #expect(duplicate.isInactive)
        registry.carbonRegister = carbon
        registry.reclaimAll()

        #expect(hotkey.isEnabled)
        #expect(!hotkey.isInactive)
        hotkey.disable()
    }

    @Test("Turning a dropped hotkey on again claims the combination anew")
    func enableAfterDrop() throws {
        let appState = AppState()
        let hotkey = try registered(appState)
        let registry = try #require(appState.settings.hotkeys.registry as? HotkeyRegistry)
        let carbon = registry.carbonRegister

        registry.releaseAll()
        registry.carbonRegister = Self.refuse
        registry.reclaimAll()
        try #require(hotkey.isInactive)

        registry.carbonRegister = carbon
        hotkey.enable()
        #expect(hotkey.isEnabled)
        #expect(!hotkey.isInactive)
        hotkey.disable()
    }

    @Test("A registration refused at the start is inactive; one with nothing to claim isn't")
    func refusedRegistration() throws {
        let appState = AppState()
        try #require(appState.settings.hotkeys.registry as? HotkeyRegistry).carbonRegister = Self.refuse
        let hotkey = Hotkey(action: .toggleSwap, keyCombination: Self.combination)
        hotkey.performSetup(with: appState)
        #expect(!hotkey.isEnabled)
        #expect(hotkey.isInactive)

        let empty = Hotkey(action: .toggleSwap)
        empty.performSetup(with: appState)
        #expect(!empty.isInactive)
        #expect(!Hotkey(action: .toggleSwap, keyCombination: Self.combination).isInactive, "Never set up, so never tried")
    }

    @Test("In the settings process the app's answer decides, and a conflict or a recording says something else")
    func settingsProcessNote() throws {
        let hotkey = Hotkey(action: .toggleSwap, keyCombination: Self.combination)
        let names = HotkeyOwnerNames()
        #expect(names.note(for: hotkey, saved: [:]) == nil, "No answer from the app yet")

        hotkey.isEnabledInApp = true
        #expect(names.note(for: hotkey, saved: [:]) == nil)

        hotkey.isEnabledInApp = false
        #expect(names.note(for: hotkey, saved: [:]) == "This shortcut isn't active. Record it again.")

        let holder = HotkeyOwner(kind: .action, id: HotkeyAction.toggleHiddenSection.rawValue)
        #expect(names.note(for: hotkey, saved: [holder: Self.combination]) == "This shortcut is also set for “Show or hide hidden items”, so it won't work here.")

        hotkey.setRecording(true)
        #expect(names.note(for: hotkey, saved: [:]) == nil)
        hotkey.setRecording(false)

        hotkey.keyCombination = nil
        #expect(names.note(for: hotkey, saved: [:]) == nil)
    }
}
