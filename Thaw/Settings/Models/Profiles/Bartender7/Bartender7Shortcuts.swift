//
//  Bartender7Shortcuts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Carbon.HIToolbox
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
    /// Keep the source spelling in the review, including the casing of UUIDs.
    private(set) var presetKeys = [String: String]()
    /// Encoded shortcuts by Rebrab item identifier.
    private(set) var items: [String: Data] = [:]
    private var clearedItems = Set<String>()
    private var sourceKeys = [HotkeyOwner: String]()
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
        "toggleZenMode": HotkeyAction.toggleZenMode.rawValue,
        "toggleFocusMode": HotkeyAction.toggleZenMode.rawValue,
        "hotkeyKeyboardNav": HotkeyAction.showItemHints.rawValue,
        "hotkey": "ToggleHiddenSection",
        "hotkeyAllItems": "ToggleAlwaysHiddenSection",
        "hotkeySearch": "SearchMenuBarItems",
    ]

    static let legacyNames = ["hotkey", "hotkeyAllItems", "hotkeySearch", "hotkeyKeyboardNav"]

    /// Rebrab's action for Bartender's Show all items, which reveals Always
    /// Hidden and so needs that section switched on.
    static let showAllAction = "ToggleAlwaysHiddenSection"

    static let unmatchedLegacyNames = ["hotkeyFullBar"]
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
        var bindings = (base.menuBarLayout.itemHotkeys ?? [:]).merging(items) { _, imported in imported }
        clearedItems.forEach { bindings[$0] = nil }
        return bindings
    }

    /// Keep existing shortcuts reserved throughout the import. Actions register
    /// before old item shortcuts are released. Among the incoming shortcuts,
    /// actions precede items, then the pointer shortcut and finally preset keys.
    mutating func checkConflicts(over base: ProfileContent, saved: [HotkeyOwner: KeyCombination]) {
        var bindings = [HotkeyOwner: KeyCombination]()
        for (id, value) in base.hotkeys {
            bindings[HotkeyOwner(kind: .action, id: id)] = try? HotkeyBindingStore.combination(from: value)
        }
        for (id, value) in base.menuBarLayout.itemHotkeys ?? [:] {
            bindings[HotkeyOwner(kind: .item, id: id)] = try? HotkeyBindingStore.combination(from: value)
        }
        let pointer = HotkeyAction.toggleThawBarAtPointer.rawValue
        let fixed = actions.keys.sorted().filter { $0 != pointer }.map { HotkeyOwner(kind: .action, id: $0) }
        let perItem = items.keys.sorted().map { HotkeyOwner(kind: .item, id: $0) }
        let owners = fixed + perItem + [HotkeyOwner(kind: .action, id: pointer)]
        for owner in owners {
            let value = owner.kind == .item ? items[owner.id] : actions[owner.id]
            guard let value, let source = sourceKeys[owner], let combo = try? HotkeyBindingStore.combination(from: value) else { continue }
            if HotkeyConflicts.owner(holding: combo, otherThan: owner, in: saved) == nil,
               HotkeyConflicts.owner(holding: combo, otherThan: owner, in: bindings) == nil {
                bindings[owner] = combo
            } else {
                if owner.kind == .item { items[owner.id] = nil } else { actions[owner.id] = nil }
                report.markNotApplied(where: { $0.area == .hotkeys && $0.subject == source }, reason: .shortcutTaken)
            }
        }
    }

    private mutating func read(name: String, value: Any?, key: String, itemKeys: [String: String], knownBundleIDs: Set<String>) {
        consumedKeys.insert(key)
        let cleared = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && !$0.boolValue } == true
        if Self.topShelfNames.contains(name) {
            if !cleared { report.notImported(.topShelf, key, reason: .topShelf) }
            return
        }
        let data = Self.encodedCombination(value)
        guard cleared || data != nil else {
            report.notImported(.hotkeys, key, reason: .shortcutUnreadable)
            return
        }
        if let action = Self.actionNames[name] {
            record(.init(kind: .action, id: action), data: data, key: key)
        } else if name.hasPrefix(Self.presetPrefix) {
            recordPreset(name: name, data: data, key: key)
        } else if name.hasPrefix(Self.itemPrefix) {
            let candidate = itemKeys[name] ?? String(name.dropFirst(Self.itemPrefix.count))
            guard let identifier = Bartender7ItemKey.parse(candidate, knownBundleIDs: knownBundleIDs).rebrabIdentifier else {
                report.notImported(.hotkeys, key, reason: .unnamedShortcutItem)
                return
            }
            record(.init(kind: .item, id: identifier), data: data, key: key)
        } else {
            report.notImported(.hotkeys, key, reason: .shortcutUnknown)
        }
    }

    private mutating func recordPreset(name: String, data: Data?, key: String) {
        let id = Bartender7Layout.presetID(String(name.dropFirst(Self.presetPrefix.count)))
        if let earlier = presetKeys.updateValue(key, forKey: id) {
            report.markNotApplied(where: { $0.subject == earlier }, reason: .supersededShortcut)
        }
        presets[id] = data
        if data != nil {
            report.imported(.hotkeys, key, note: "preset shortcut", activation: .applyShortcut)
        }
    }

    private mutating func record(_ owner: HotkeyOwner, data: Data?, key: String) {
        if let earlier = sourceKeys.updateValue(key, forKey: owner) {
            report.markNotApplied(where: { $0.subject == earlier }, reason: .supersededShortcut)
        }
        if owner.kind == .action {
            actions[owner.id] = data
            if data == nil { clearedActions.insert(owner.id) } else { clearedActions.remove(owner.id) }
        } else {
            items[owner.id] = data
            if data == nil { clearedItems.insert(owner.id) } else { clearedItems.remove(owner.id) }
        }
        let title: LocalizedStringResource? = owner.kind == .item ? "item shortcut" : HotkeyAction(rawValue: owner.id)?.title
        report.imported(.hotkeys, key, note: data == nil ? "cleared" : title)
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

    /// Only the function row can safely register as a shortcut without modifiers.
    private static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    /// A stored Bartender shortcut as Rebrab's encoded key combination, or nil.
    static func encodedCombination(_ value: Any?) -> Data? {
        guard let stored = Bartender7Values.dictionary(value) else { return nil }
        let modifiers: Modifiers
        let keyCode: Int?
        if let flags = stored["carbonModifiers"] {
            guard let carbon = Bartender7Values.integer(flags), carbon & ~0x1B00 == 0 else { return nil }
            keyCode = Bartender7Values.integer(stored["carbonKeyCode"])
            modifiers = carbonModifiers(carbon)
        } else {
            let flags = stored["modifierFlags"] ?? stored["modifiers"]
            guard let cocoa = Bartender7Values.integer(flags), let code = Bartender7Values.integer(stored["keyCode"]) else { return nil }
            let allowed = functionKeys.contains(code) ? 0x9E0000 : 0x1E0000
            guard cocoa & ~allowed == 0 else { return nil }
            keyCode = code
            modifiers = cocoaModifiers(cocoa)
        }
        guard let keyCode, !modifiers.isEmpty || functionKeys.contains(keyCode),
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
