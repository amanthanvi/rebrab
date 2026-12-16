//
//  NotchSettings+Reset.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension NotchSettings {
    /// Reset may run in the separate Settings process. Stop collection and revoke
    /// network access, preserving private history and installed-hook recovery data.
    static func reset(in store: UserDefaults) {
        store.removeObject(forKey: Key.isEnabled.rawValue)
        store.removeObject(forKey: NotchNetworkAccess.allowedModulesKey)
        ArtworkConsent.reset(in: store)
        for key in Key.allCases where key != .isEnabled {
            store.removeObject(forKey: key.rawValue)
        }
        store.set(UUID().uuidString, forKey: "NotchResetID")
    }

    /// Observe a single write after all keys have changed, including a reset from
    /// another process. Listening only to the master switch can miss a second reset.
    func observeReset() {
        let defaults = store
        resetObservation = defaults.observe(\.notchResetID, options: []) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, resetObservation != nil else { return }
                reload()
            }
        }
    }

    func endResetObservation() {
        resetObservation?.invalidate()
        resetObservation = nil
    }
}

extension UserDefaults {
    @objc(NotchResetID) dynamic var notchResetID: String? {
        object(forKey: "NotchResetID") as? String
    }
}
