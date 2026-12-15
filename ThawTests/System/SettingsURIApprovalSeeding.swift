//
//  SettingsURIApprovalSeeding.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import Thaw

extension SettingsURIHandler {
    /// Test support only: seeds an approval straight into the stored list, pinned to a team or, for code without a team,
    /// a code hash, with no attempt, switch or transaction check. The app has no such writer: an ordinary Allow writes
    /// through `promptForAuthorization`, and Privacy through its transaction (#414). Approving an app already listed
    /// replaces the identity it was pinned to.
    static func addToWhitelist(bundleId: String, teamIdentifier: String? = nil, codeHash: String? = nil) {
        var whitelist = Defaults.stringArray(forKey: .settingsURIWhitelist) ?? []
        let isListed = whitelist.contains(bundleId)
        guard !isListed || teamIdentifier != nil || codeHash != nil else { return }
        if !isListed {
            whitelist.append(bundleId)
            Defaults.set(whitelist, forKey: .settingsURIWhitelist)
        }
        var identities = loadIdentityMap(.settingsURISigningIdentities)
        identities[bundleId] = teamIdentifier
        Self.seed(identities, key: .settingsURISigningIdentities)
        var codeHashes = loadIdentityMap(.settingsURICodeHashes)
        codeHashes[bundleId] = teamIdentifier == nil ? codeHash : nil
        Self.seed(codeHashes, key: .settingsURICodeHashes)
        ApprovalsSettingsLink.notifyListChanged()
    }

    /// Stores an identity map as the app does: JSON of identifier to pin.
    private static func seed(_ map: [String: String], key: Defaults.Key) {
        if let data = try? JSONEncoder().encode(map) {
            Defaults.set(data, forKey: key)
        }
    }
}
