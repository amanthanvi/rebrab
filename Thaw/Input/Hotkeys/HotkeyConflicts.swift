//
//  HotkeyConflicts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawUI

/// Where a shortcut is saved: which of the four stores, and its key there.
nonisolated struct HotkeyOwner: Hashable, Sendable {
    enum Kind: Int, CaseIterable, Sendable {
        /// A built-in action, keyed by its HotkeyAction raw value.
        case action
        /// A profile, keyed by its ID.
        case profile
        /// A menu bar item, keyed by its identifier.
        case item
        /// A notch action, keyed `<module>.<action>`.
        case notch

        /// The store this kind of shortcut is saved in.
        func store(defaults: UserDefaults?) -> HotkeyBindingStore {
            let key: Defaults.Key = switch self {
            case .action: .hotkeys
            case .profile: .profileHotkeys
            case .item: .menuBarItemHotkeys
            case .notch: .notchHotkeys
            }
            return HotkeyBindingStore(key: key, defaults: defaults)
        }
    }

    let kind: Kind
    let id: String
}

/// One combination, one action (HK-017). macOS lets only one registration hold a combination, so a second binding
/// of it is saved but never fires. These checks read what the four stores hold; both the app and the settings
/// process read the same defaults domain.
nonisolated enum HotkeyConflicts {
    /// Every saved shortcut across the four stores. A binding that doesn't decode, or a stored null, is left out.
    static func saved(defaults: UserDefaults? = nil) -> [HotkeyOwner: KeyCombination] {
        var saved = [HotkeyOwner: KeyCombination]()
        for kind in HotkeyOwner.Kind.allCases {
            for (id, data) in kind.store(defaults: defaults).rawBindings() {
                if let combination = try? HotkeyBindingStore.combination(from: data) {
                    saved[HotkeyOwner(kind: kind, id: id)] = combination
                }
            }
        }
        return saved
    }

    /// Another owner that holds combination, or nil. A cleared shortcut (nil) holds nothing, and an owner is never
    /// its own conflict. Where several hold it, the first by store and then key is named, so the answer is stable.
    static func owner(
        holding combination: KeyCombination?,
        otherThan owner: HotkeyOwner?,
        in saved: [HotkeyOwner: KeyCombination]
    ) -> HotkeyOwner? {
        guard let combination else { return nil }
        return saved
            .filter { $0.value == combination && $0.key != owner }
            .keys
            .min { ($0.kind.rawValue, $0.id) < ($1.kind.rawValue, $1.id) }
    }
}
