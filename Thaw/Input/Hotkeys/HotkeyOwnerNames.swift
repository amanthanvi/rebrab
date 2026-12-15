//
//  HotkeyOwnerNames.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawUI

/// What a note about a shortcut in use calls the shortcut that holds the combination: as the Shortcuts pane names it
/// where that can be looked up, otherwise by its kind. An item in a locked section is never named (MB-SEC-056).
@MainActor
struct HotkeyOwnerNames {
    var profile: (String) -> String? = { _ in nil }
    var item: (String) -> String? = { _ in nil }
    var isScreened: (String) -> Bool = { _ in false }
    var notch: (String) -> String? = { _ in nil }

    func name(of owner: HotkeyOwner) -> String {
        switch owner.kind {
        case .action:
            HotkeyAction(rawValue: owner.id)?.title.map { quoted(String(localized: $0)) }
                ?? String(localized: "another action", comment: "Names a shortcut already in use that can't be named")
        case .profile:
            profile(owner.id).map(quoted)
                ?? String(localized: "a profile", comment: "Names a profile's shortcut already in use when its name isn't known")
        case .item:
            (isScreened(owner.id) ? nil : item(owner.id)).map(quoted)
                ?? String(localized: "a menu bar item", comment: "Names an item's shortcut already in use when the item can't be named")
        case .notch:
            notch(owner.id).map(quoted)
                ?? String(localized: "a Notch action", comment: "Names a notch action's shortcut already in use when it isn't running")
        }
    }

    /// The note under a recorder: the shortcut that refused its last recording, the one that holds its combination
    /// when it couldn't claim it, or that it isn't active when no other shortcut explains why (#334). Nil when there is
    /// nothing to say. saved defaults to the four stores.
    func note(for hotkey: Hotkey, saved: [HotkeyOwner: KeyCombination]? = nil) -> String? {
        if let holder = hotkey.refusedFor {
            return String(localized: "Already used for \(name(of: holder)).", comment: "Under a shortcut recorder: the recorded shortcut was not saved")
        }
        if let holder = hotkey.savedConflict(saved: saved) {
            return String(
                localized: "This shortcut is also set for \(name(of: holder)), so it won't work here.",
                comment: "Under a shortcut recorder whose saved shortcut another one holds"
            )
        }
        if hotkey.isInactive {
            return String(
                localized: "This shortcut isn't active. Record it again.",
                comment: "Under a shortcut recorder whose saved shortcut the app couldn't turn on, or lost after a menu"
            )
        }
        return nil
    }

    private func quoted(_ name: String) -> String {
        String(localized: "“\(name)”", comment: "A shortcut's name, quoted, in a note about a shortcut already in use")
    }

    /// Best-effort display name for an item that isn't on the bar: the saved custom name if there is one, otherwise
    /// the title component of its identifier.
    static func lastKnownName(for identifier: String, customNames: [String: String]) -> String {
        if let custom = customNames[identifier], !custom.isEmpty {
            return custom
        }
        // identifier is "namespace:title[:index]"; surface the title component.
        let parts = identifier.split(separator: ":")
        if parts.count >= 2 {
            return String(parts[1])
        }
        return identifier
    }
}

extension HotkeyOwnerNames {
    /// The names the app and the settings process know: profiles, the items on the bar or saved, and running notch actions.
    static func live(_ appState: AppState) -> HotkeyOwnerNames {
        HotkeyOwnerNames(
            profile: { [weak appState] id in
                appState?.profileManager.profiles.first { $0.id.uuidString == id }?.name
            },
            item: { [weak appState] id in
                if let item = appState?.itemManager.managedItems.first(where: { $0.uniqueIdentifier == id }) {
                    return item.displayName
                }
                let customNames = Defaults.dictionary(forKey: .menuBarItemCustomNames) as? [String: String] ?? [:]
                return lastKnownName(for: id, customNames: customNames)
            },
            isScreened: { [weak appState] id in
                appState?.menuBarManager.revealGate.isScreened(id) ?? true
            },
            notch: { [weak appState] key in
                appState?.notchSuite.hotkeyActions.first { $0.key == key }?.action.title
            }
        )
    }
}
