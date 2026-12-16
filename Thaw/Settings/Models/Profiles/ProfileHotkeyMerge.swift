//
//  ProfileHotkeyMerge.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawUI

/// The shortcuts a profile leaves in place when applied.
nonisolated enum ProfileHotkeyMerge {
    struct Result {
        var bindings: [String: Data]
        var combinations: [String: KeyCombination] = [:]
        var unreadable: Set<String> = []
    }

    private static let diagLog = DiagLog(category: "ProfileHotkeyMerge")

    /// The preview compares the stored form. An older profile only sets the actions it stores.
    static func merged(current: [String: Data], profile: [String: Data], knownActions: [String]?) -> [String: Data] {
        var merged = current
        for action in knownActions ?? Array(profile.keys) {
            merged[action] = profile[action]
        }
        return merged
    }

    /// Malformed values preserve the current binding. An encoded null explicitly clears it.
    static func validated(current: [String: Data], profile: [String: Data], scope: Set<String>) -> Result {
        var result = Result(bindings: current)
        for action in scope {
            do {
                if let data = profile[action], let combination = try HotkeyBindingStore.combination(from: data) {
                    result.bindings[action] = data
                    result.combinations[action] = combination
                } else {
                    result.bindings[action] = nil
                }
            } catch {
                result.unreadable.insert(action)
            }
        }
        return result
    }

    /// Actions and items share a registry. Release every changing owner before any new claims,
    /// so a swap works in either order. A working shortcut that stays put keeps its registration.
    @MainActor
    static func apply(_ profile: Profile, to settings: HotkeysSettings, items manager: MenuBarManager) {
        let scope = Set(profile.hotkeyActions ?? Array(profile.hotkeys.keys))
        let actions = save(profile.hotkeys, to: .actions, scope: scope)
        let items = save(profile.menuBarLayout.itemHotkeys ?? [:], to: .items, scope: nil)
        var targets = [(hotkey: Hotkey, combination: KeyCombination?)]()
        if let actions {
            for hotkey in settings.hotkeys {
                let id = hotkey.action.rawValue
                guard scope.contains(id), !actions.unreadable.contains(id) else { continue }
                targets.append((hotkey, actions.combinations[id]))
            }
        }
        if let items {
            for (id, hotkey) in manager.itemHotkeys where !items.unreadable.contains(id) {
                targets.append((hotkey, items.combinations[id]))
            }
        }
        let changes = targets.filter { $0.hotkey.keyCombination != $0.combination || $0.hotkey.registrationFailed }
        for (hotkey, _) in changes {
            hotkey.releaseRegistration()
        }
        for (hotkey, combination) in changes {
            hotkey.keyCombination = combination
        }
        if let items {
            manager.rebuildItemHotkeys(preserving: items.unreadable.intersection(manager.itemHotkeys.keys))
        }
    }

    private static func save(_ profile: [String: Data], to store: HotkeyBindingStore, scope: Set<String>?) -> Result? {
        let current = store.rawBindings()
        var result = validated(current: current, profile: profile, scope: scope ?? Set(current.keys).union(profile.keys))
        reportUnreadable(result.unreadable.count, isItem: scope == nil)
        guard let unknown = store.replaceReadableBindings(result.bindings) else { return nil }
        result.unreadable.formUnion(unknown)
        return result
    }

    private static func reportUnreadable(_ count: Int, isItem: Bool) {
        if count > 0 {
            diagLog.warning("Profile left \(Int(count)) unreadable \(isItem ? "item" : "action") shortcut(s) unchanged")
        }
    }

    /// The actions a profile saved now knows.
    @MainActor
    static var currentActions: [String] {
        HotkeyAction.settingsActions.map(\.rawValue)
    }
}
