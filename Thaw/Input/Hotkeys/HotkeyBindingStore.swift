//
//  HotkeyBindingStore.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import ThawUI

/// One defaults dictionary of saved shortcuts: each value a JSON-encoded KeyCombination,
/// keyed by action, profile ID or item identifier.
nonisolated struct HotkeyBindingStore {
    let key: Defaults.Key
    /// A store to use in place of the app's; nil follows Defaults.store, also when that is swapped later.
    var defaults: UserDefaults?

    private var store: UserDefaults {
        defaults ?? Defaults.store
    }

    /// Shortcuts for the built-in actions, keyed by HotkeyAction raw value.
    static var actions: HotkeyBindingStore { HotkeyBindingStore(key: .hotkeys) }
    /// The shortcut that applies each profile, keyed by profile ID.
    static var profiles: HotkeyBindingStore { HotkeyBindingStore(key: .profileHotkeys) }
    /// The shortcut that opens each menu bar item, keyed by item identifier.
    static var items: HotkeyBindingStore { HotkeyBindingStore(key: .menuBarItemHotkeys) }
    /// The shortcut for each notch module action, keyed by the action's ID.
    static var notch: HotkeyBindingStore { HotkeyBindingStore(key: .notchHotkeys) }

    /// The bindings this build can read, still encoded.
    func rawBindings() -> [String: Data] {
        (storedBindings() ?? [:]).compactMapValues { $0 as? Data }
    }

    /// A missing dictionary is empty. An object of an unknown type cannot be replaced safely.
    private func storedBindings() -> [String: Any]? {
        guard let value = store.object(forKey: key.rawValue) else { return [:] }
        return value as? [String: Any]
    }

    /// Replaces the readable bindings. Returns the keys kept because their types are unknown,
    /// or nil when the dictionary could not be read at all.
    @discardableResult
    func replaceReadableBindings(_ bindings: [String: Data]) -> Set<String>? {
        guard let saved = storedBindings() else { return nil }
        let unreadable = saved.filter { !($0.value is Data) }
        store.set(unreadable.merging(bindings) { unknown, _ in unknown }, forKey: key.rawValue)
        return Set(unreadable.keys)
    }

    /// Replaces every saved binding.
    func setRawBindings(_ bindings: [String: Data]) {
        store.set(bindings, forKey: key.rawValue)
    }

    /// The combination an encoded binding holds; nil for a stored JSON null.
    static func combination(from data: Data) throws -> KeyCombination? {
        try JSONDecoder().decode(KeyCombination?.self, from: data)
    }

    /// Saves one binding. A cleared binding removes its key; encoding the optional would store a dead JSON null.
    func set(_ combination: KeyCombination?, for identifier: String) throws {
        try setEncoded(combination.map { try JSONEncoder().encode($0) }, for: identifier)
    }

    func setEncoded(_ data: Data?, for identifier: String) throws {
        guard var bindings = storedBindings(), bindings[identifier].map({ $0 is Data }) != false else {
            throw CocoaError(.fileReadCorruptFile)
        }
        bindings[identifier] = data
        store.set(bindings, forKey: key.rawValue)
    }
}
