//
//  InactiveNotchShortcutTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawUI

@MainActor
@Suite("Saved shortcuts for disabled modules", .scratchDefaults)
struct InactiveNotchShortcutTests {
    private let chord = KeyCombination(key: .k, modifiers: [.option, .command])
    private let key = "clipboard.openClipboard"

    @Test("Clear frees the combination across relaunch without turning on the module")
    func clearInactive() throws {
        let suite = NotchSuiteController(usesSystemPermissions: false)
        let store = HotkeyBindingStore.notch
        try store.set(chord, for: key)
        let owner = HotkeyOwner(kind: .notch, id: key)
        #expect(HotkeyConflicts.saved()[owner] == chord)
        let saved = try #require(SavedNotchShortcut(key: key))
        #expect(saved.combination == chord)
        #expect(saved.clear(in: suite))
        #expect(HotkeyConflicts.owner(holding: chord, otherThan: nil, in: HotkeyConflicts.saved()) == nil)
        try HotkeyBindingStore.actions.set(chord, for: HotkeyAction.toggleZenMode.rawValue)
        #expect(SavedNotchShortcut(key: key) == nil)
        #expect(!suite.isRunning)
        #expect(suite.running.isEmpty)
        #expect(!NotchSuiteController(usesSystemPermissions: false).settings.isEnabled)
    }

    @Test("A stale button cannot clear a replacement or an action that went live")
    func replacement() throws {
        let suite = NotchSuiteController(usesSystemPermissions: false)
        let store = HotkeyBindingStore.notch
        try store.set(chord, for: key)
        let original = try #require(SavedNotchShortcut(key: key))
        let newChord = KeyCombination(key: .j, modifiers: [.option, .command])
        try store.set(newChord, for: key)
        #expect(!original.clear(in: suite))
        let updated = try #require(SavedNotchShortcut(key: key))
        suite.hotkeys[key] = Hotkey(action: .notchModuleAction, owner: HotkeyOwner(kind: .notch, id: key))
        #expect(!updated.clear(in: suite))
        #expect(SavedNotchShortcut(key: key)?.combination == newChord)
    }
}
