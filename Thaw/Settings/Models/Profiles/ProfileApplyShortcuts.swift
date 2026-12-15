//
//  ProfileApplyShortcuts.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import ThawUI

/// The shortcut that applies each profile, stored apart from the profile files
/// under ProfileHotkeys, keyed by profile ID.
nonisolated struct ProfileApplyShortcuts {
    var defaults: UserDefaults = Defaults.store

    private var store: HotkeyBindingStore {
        HotkeyBindingStore(key: .profileHotkeys, defaults: defaults)
    }

    func shortcut(for profileID: UUID) -> Data? {
        store.rawBindings()[profileID.uuidString]
    }

    /// Whether an imported or restored profile may take this shortcut: it must read as a combination no saved shortcut in
    /// any of the four stores holds, nor one claimed beside it. One combination, one action (HK-017), as the recorder
    /// refuses, since a second binding would never fire. An import's preview asks the same before writing (#526).
    static func canAdopt(_ shortcut: Data?, saved: [HotkeyOwner: KeyCombination], alongside claimed: [KeyCombination] = []) -> Bool {
        guard let shortcut, let combination = try? HotkeyBindingStore.combination(from: shortcut) else { return false }
        return HotkeyConflicts.owner(holding: combination, otherThan: nil, in: saved) == nil && !claimed.contains(combination)
    }

    /// Why an import's profile comes in without its shortcut.
    nonisolated enum Refusal { case unreadable, taken }

    /// The shortcuts one import gives its profiles, claimed in the order the write adopts them.
    nonisolated struct Claims {
        let saved: [HotkeyOwner: KeyCombination]
        private var claimed = [KeyCombination]()

        init(saved: [HotkeyOwner: KeyCombination]) {
            self.saved = saved
        }

        /// Claims shortcut for the next profile, as adopt will decide, or says why that profile can't have it.
        mutating func claim(_ shortcut: Data?) -> Refusal? {
            guard let shortcut, let combination = try? HotkeyBindingStore.combination(from: shortcut) else { return .unreadable }
            guard ProfileApplyShortcuts.canAdopt(shortcut, saved: saved, alongside: claimed) else { return .taken }
            claimed.append(combination)
            return nil
        }
    }

    /// Gives an imported or restored profile its shortcut, unless canAdopt refuses it. Returns whether it was set.
    @discardableResult
    func adopt(_ shortcut: Data?, for profileID: UUID) -> Bool {
        guard let shortcut, Self.canAdopt(shortcut, saved: HotkeyConflicts.saved(defaults: defaults)) else { return false }
        do {
            try store.setEncoded(shortcut, for: profileID.uuidString)
            return true
        } catch {
            return false
        }
    }
}
