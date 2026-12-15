//
//  ProfileHotkeyMerge.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The shortcuts a profile leaves in place when applied.
nonisolated enum ProfileHotkeyMerge {
    struct Result {
        var bindings: [String: Data]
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
                if let data = profile[action], try HotkeyBindingStore.combination(from: data) != nil {
                    result.bindings[action] = data
                } else {
                    result.bindings[action] = nil
                }
            } catch {
                result.unreadable.insert(action)
            }
        }
        return result
    }

    @MainActor
    static func applyActions(_ profile: [String: Data], knownActions: [String]?, to settings: HotkeysSettings) {
        let store = HotkeyBindingStore.actions
        let result = validated(current: store.rawBindings(), profile: profile, scope: Set(knownActions ?? Array(profile.keys)))
        reportUnreadable(result.unreadable.count, isItem: false)
        guard let unknown = store.replaceReadableBindings(result.bindings) else { return }
        let preserved = result.unreadable.union(unknown)
        for hotkey in settings.hotkeys where !preserved.contains(hotkey.action.rawValue) {
            do {
                hotkey.keyCombination = try result.bindings[hotkey.action.rawValue].flatMap(HotkeyBindingStore.combination(from:))
            } catch {
                diagLog.warning("Could not read a saved action shortcut")
            }
        }
    }

    @MainActor
    static func applyItems(_ profile: [String: Data], to manager: MenuBarManager) {
        let store = HotkeyBindingStore.items
        let current = store.rawBindings()
        let result = validated(current: current, profile: profile, scope: Set(current.keys).union(profile.keys))
        reportUnreadable(result.unreadable.count, isItem: true)
        guard store.replaceReadableBindings(result.bindings) != nil else { return }
        manager.rebuildItemHotkeys()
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
