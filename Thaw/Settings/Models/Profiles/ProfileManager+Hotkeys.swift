//
//  ProfileManager+Hotkeys.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

extension ProfileManager {
    /// Creates hotkeys for all profiles and observes their changes.
    /// Called during setup and whenever the profile list changes.
    func rebuildProfileHotkeys() {
        guard let appState else { return }

        for (_, hotkey) in profileHotkeys {
            hotkey.disable()
        }
        hotkeyProfileMap.removeAll()
        // With profiles off the shortcuts stay saved but nothing listens for them.
        guard ProfilesFeature.isOnInDefaults, manifestLoadError == nil else {
            profileHotkeys = [:]
            return
        }

        // Clean up orphaned hotkey entries for deleted profiles.
        let profileIDs = Set(profiles.map(\.id.uuidString))
        let store = HotkeyBindingStore.profiles
        let everySaved = store.rawBindings()
        let saved = everySaved.filter { profileIDs.contains($0.key) }
        if saved.count != everySaved.count {
            store.replaceReadableBindings(saved)
        }

        var newHotkeys: [UUID: Hotkey] = [:]
        for meta in profiles {
            let profileID = meta.id

            // Create a hotkey with .profileApply (no-op action) so the
            // default Listener doesn't trigger unwanted side effects.
            let hotkey = Hotkey(action: .profileApply, owner: HotkeyOwner(kind: .profile, id: profileID.uuidString))
            hotkey.performSetup(with: appState)

            if let data = saved[meta.id.uuidString],
               let combo = try? HotkeyBindingStore.combination(from: data)
            {
                hotkey.keyCombination = combo
            }

            hotkeyProfileMap[ObjectIdentifier(hotkey)] = profileID

            // Assign after loading so the callback persists only future recorder changes.
            hotkey.keyCombinationDidChange = { [weak self, weak hotkey] in
                guard let self, let hotkey else { return }
                let newCombo = hotkey.keyCombination
                try? store.set(newCombo, for: profileID.uuidString)
                hotkeyProfileMap[ObjectIdentifier(hotkey)] = newCombo != nil ? profileID : nil
            }

            newHotkeys[meta.id] = hotkey
        }
        profileHotkeys = newHotkeys
    }
}
