//
//  Bartender7Shortcuts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawUI

/// Reads Bartender's keyboard shortcuts.
///
/// Bartender 7 keeps each shortcut under KeyboardShortcuts_<name> as JSON
/// holding a Carbon key code and Carbon modifier mask; false means the person
/// cleared it. Preset shortcuts are named golden-gate-profile-<preset id>, and
/// item shortcuts golden-gate-item-<id>, described by the per-item-hotkeys list
/// that names each one's item. The Bartender 5 and 6 recorders stored hotkey,
/// hotkeyAllItems, hotkeyFullBar, hotkeyKeyboardNav and hotkeySearch as a key
/// code and Cocoa modifier flags.
nonisolated struct Bartender7Shortcuts {
    /// Encoded shortcuts by Rebrab action, as profiles store them.
    private(set) var actions: [String: Data] = [:]
    /// Rebrab actions whose shortcut Bartender cleared. Applying the profile
    /// clears them in Rebrab too, rather than leaving an old one in place.
    private(set) var clearedActions = Set<String>()
    /// Encoded shortcuts by Bartender preset id.
    private(set) var presets: [String: Data] = [:]
    /// Encoded shortcuts by Rebrab item identifier.
    private(set) var items: [String: Data] = [:]
    private(set) var report = Bartender7ImportReport()
    private(set) var consumedKeys = Set<String>()

    static let prefix = "KeyboardShortcuts_"
    /// The most shortcuts read; Bartender has a few dozen at most.
    static let maxShortcuts = 500
    static let presetPrefix = "golden-gate-profile-"
    static let itemPrefix = "golden-gate-item-"
    private static let pointerName = "showBartenderBarAtMouse"

    /// Bartender's names for its global shortcuts, and the raw value of the
    /// Rebrab HotkeyAction each becomes, which is how profiles key them.
    static let actionNames: [String: String] = [
        "showHiddenItems": "ToggleHiddenSection",
        "showAllItems": "ToggleAlwaysHiddenSection",
        pointerName: HotkeyAction.toggleThawBarAtPointer.rawValue,
        "quickSearch": "SearchMenuBarItems",
        "hotkey": "ToggleHiddenSection",
        "hotkeyAllItems": "ToggleAlwaysHiddenSection",
        "hotkeySearch": "SearchMenuBarItems",
    ]

    static let legacyNames = ["hotkey", "hotkeyAllItems", "hotkeySearch"]

    /// Rebrab's action for Bartender's Show all items, which reveals Always
    /// Hidden and so needs that section switched on.
    static let showAllAction = "ToggleAlwaysHiddenSection"

    static let unmatchedLegacyNames: Set<String> = ["hotkeyFullBar", "hotkeyKeyboardNav"]
    static let topShelfNames: Set<String> = ["toggleClipboard", "toggleFiles", "toggleTray"]

    init(domain: [String: Any], knownBundleIDs: Set<String>) {
        let itemKeys = Self.itemKeysByName(domain["per-item-hotkeys"])
        consumedKeys.insert("per-item-hotkeys")
        // The older recorders first, so a Bartender 7 shortcut for the same action wins.
        for name in Self.legacyNames where domain[name] != nil {
            read(name: name, value: domain[name], key: name, itemKeys: itemKeys, knownBundleIDs: knownBundleIDs)
        }
        for name in Self.unmatchedLegacyNames where domain[name] != nil {
            consumedKeys.insert(name)
            report.notImported(.hotkeys, name, reason: .noEquivalent)
        }
        for key in domain.keys.sorted().lazy.filter({ $0.hasPrefix(Self.prefix) }).prefix(Self.maxShortcuts) {
            let name = String(key.dropFirst(Self.prefix.count))
            read(name: name, value: domain[key], key: key, itemKeys: itemKeys, knownBundleIDs: knownBundleIDs)
        }
    }

    func actionBindings(over base: ProfileContent) -> [String: Data] {
        var bindings = base.hotkeys.merging(actions) { _, imported in imported }
        clearedActions.forEach { bindings[$0] = nil }
        return bindings
    }

    func itemBindings(over base: ProfileContent) -> [String: Data] {
        (base.menuBarLayout.itemHotkeys ?? [:]).merging(items) { _, imported in imported }
    }

    /// Keep the user's binding when the pointer shortcut would collide with another action or item
    /// the profile applies, or with a shortcut outside the profile.
    mutating func checkPointerShortcut(over base: ProfileContent, saved: [HotkeyOwner: KeyCombination]) {
        let action = HotkeyAction.toggleThawBarAtPointer.rawValue
        guard let data = actions[action], let combination = try? HotkeyBindingStore.combination(from: data) else { return }
        var bindings = saved
        for (id, value) in actionBindings(over: base) {
            bindings[HotkeyOwner(kind: .action, id: id)] = try? HotkeyBindingStore.combination(from: value)
        }
        for id in clearedActions {
            bindings[HotkeyOwner(kind: .action, id: id)] = nil
        }
        for (id, value) in itemBindings(over: base) {
            bindings[HotkeyOwner(kind: .item, id: id)] = try? HotkeyBindingStore.combination(from: value)
        }
        let owner = HotkeyOwner(kind: .action, id: action)
        // Actions register before old item shortcuts are released, including items the import changes.
        guard HotkeyConflicts.owner(holding: combination, otherThan: owner, in: saved) != nil
            || HotkeyConflicts.owner(holding: combination, otherThan: owner, in: bindings) != nil else { return }
        actions[action] = nil
        report.markNotApplied(where: { $0.area == .hotkeys && $0.subject == Self.prefix + Self.pointerName }, reason: .shortcutTaken)
    }

    private mutating func read(name: String, value: Any?, key: String, itemKeys: [String: String], knownBundleIDs: Set<String>) {
        consumedKeys.insert(key)
        // A cleared shortcut carries nothing over, and it overrides an older recorder's one.
        if Bartender7Values.bool(value) == false, !(value is String) {
            if let action = Self.actionNames[name] {
                actions[action] = nil
                clearedActions.insert(action)
                report.imported(.hotkeys, key, note: "cleared")
            }
            return
        }
        if Self.topShelfNames.contains(name) {
            report.notImported(.topShelf, key, reason: .topShelf)
            return
        }
        guard let data = Self.encodedCombination(value) else {
            report.notImported(.hotkeys, key, reason: .shortcutUnreadable)
            return
        }
        if let action = Self.actionNames[name] {
            actions[action] = data
            clearedActions.remove(action)
            report.imported(.hotkeys, key, note: HotkeyAction(rawValue: action)?.title)
        } else if name.hasPrefix(Self.presetPrefix) {
            presets[String(name.dropFirst(Self.presetPrefix.count))] = data
            report.imported(.hotkeys, key, note: "preset shortcut", activation: .applyShortcut)
        } else if name.hasPrefix(Self.itemPrefix) {
            readItem(name: name, data: data, key: key, itemKey: itemKeys[name], knownBundleIDs: knownBundleIDs)
        } else {
            report.notImported(.hotkeys, key, reason: .shortcutUnknown)
        }
    }

    private mutating func readItem(name: String, data: Data, key: String, itemKey: String?, knownBundleIDs: Set<String>) {
        let candidate = itemKey ?? String(name.dropFirst(Self.itemPrefix.count))
        guard let identifier = Bartender7ItemKey.parse(candidate, knownBundleIDs: knownBundleIDs).rebrabIdentifier else {
            report.notImported(.hotkeys, key, reason: .unnamedShortcutItem)
            return
        }
        items[identifier] = data
        report.imported(.hotkeys, key, note: "item shortcut")
    }

    /// The per-item-hotkeys list: each entry names its shortcut and its item.
    private static func itemKeysByName(_ value: Any?) -> [String: String] {
        var keys = [String: String]()
        for case let entry as [String: Any] in Bartender7Values.array(value) ?? [] {
            if let name = Bartender7Values.string(entry["keyName"]), let item = Bartender7Values.string(entry["stableItemKey"]) {
                keys[name] = item
            }
        }
        return keys
    }

    /// A stored Bartender shortcut as Rebrab's encoded key combination, or nil.
    static func encodedCombination(_ value: Any?) -> Data? {
        guard let stored = Bartender7Values.dictionary(value) else { return nil }
        let modifiers: Modifiers
        let keyCode: Int?
        if let carbon = Bartender7Values.int(stored["carbonModifiers"]) {
            keyCode = Bartender7Values.int(stored["carbonKeyCode"])
            modifiers = carbonModifiers(carbon)
        } else {
            keyCode = Bartender7Values.int(stored["keyCode"])
            modifiers = cocoaModifiers(Bartender7Values.int(stored["modifierFlags"] ?? stored["modifiers"]) ?? 0)
        }
        guard let keyCode,
              let data = try? JSONEncoder().encode([keyCode, modifiers.rawValue]),
              // Decoding checks the key code is one Rebrab can register.
              (try? JSONDecoder().decode(KeyCombination.self, from: data)) != nil
        else { return nil }
        return data
    }

    private static func carbonModifiers(_ mask: Int) -> Modifiers {
        var modifiers: Modifiers = []
        if mask & 0x100 != 0 { modifiers.insert(.command) }
        if mask & 0x200 != 0 { modifiers.insert(.shift) }
        if mask & 0x800 != 0 { modifiers.insert(.option) }
        if mask & 0x1000 != 0 { modifiers.insert(.control) }
        return modifiers
    }

    private static func cocoaModifiers(_ flags: Int) -> Modifiers {
        var modifiers: Modifiers = []
        if flags & (1 << 17) != 0 { modifiers.insert(.shift) }
        if flags & (1 << 18) != 0 { modifiers.insert(.control) }
        if flags & (1 << 19) != 0 { modifiers.insert(.option) }
        if flags & (1 << 20) != 0 { modifiers.insert(.command) }
        return modifiers
    }
}
