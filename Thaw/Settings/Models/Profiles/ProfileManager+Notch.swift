//
//  ProfileManager+Notch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension ProfileManager {
    /// Keeps a profile's own parts through an update from the current state: its script hooks,
    /// and its notch arrangement, taken afresh if it has one (a profile without stays without).
    func keepOwnParts(of profile: Profile, in content: inout ProfileContent, appState: AppState) {
        content.automation = profile.automation
        // A build without the suite must leave an imported arrangement intact.
        content.notch = profile.notch.map { saved in
            appState.notchSuite.registry.isAvailable ? appState.notchSuite.notchProfilePart() : saved
        }
    }

    /// Legacy false or missing flags are inspected once, at app setup. A profile that cannot be read can recover later.
    /// Edit the stored rows in place so the repair keeps fields from newer writers.
    func recoverLegacyNotchMetadata() {
        guard profiles.contains(where: \.needsNotchInspection),
              let original = try? Data(contentsOf: manifestURL),
              let stored = try? decoder.decode([ProfileMetadata].self, from: original),
              var rows = (try? JSONSerialization.jsonObject(with: original)) as? [[String: Any]],
              rows.count == stored.count
        else { return }
        var repaired = stored
        for index in repaired.indices where repaired[index].needsNotchInspection {
            guard let profile = try? loadProfile(id: repaired[index].id) else { continue }
            let includesNotch = profile.notch != nil
            repaired[index].includesNotch = includesNotch
            repaired[index].notchMetadataInspected = true
            rows[index]["includesNotch"] = includesNotch
            rows[index]["notchMetadataInspected"] = true
        }
        guard repaired != stored else { return }
        do {
            guard try Data(contentsOf: manifestURL) == original else { return }
            let data = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys, .prettyPrinted])
            try data.write(to: manifestURL, options: .atomic)
            profiles = repaired
        } catch {
            diagLog.warning("Could not save recovered profile notch metadata")
        }
    }

    /// Includes the current notch arrangement in a profile or leaves it out.
    func setNotchIncluded(_ included: Bool, profileID id: UUID, appState: AppState) throws {
        guard appState.notchSuite.registry.isAvailable else {
            throw ProfilePageFailure(message: String(localized: "Notch settings are unavailable in this version of Rebrab."))
        }
        var profile = try loadProfile(id: id)
        profile.notch = included ? appState.notchSuite.notchProfilePart() : nil
        profile.modifiedAt = Date()
        try replaceProfile(profile)
    }
}

extension ProfileMetadata {
    fileprivate var needsNotchInspection: Bool {
        includesNotch != true && notchMetadataInspected != true
    }

    /// Takes what the manifest mirrors from a profile written again: when it changed, and
    /// whether it carries a notch arrangement.
    mutating func refresh(from profile: Profile) {
        modifiedAt = profile.modifiedAt
        replacementID = UUID()
        includesNotch = profile.notch == nil ? nil : true
        notchMetadataInspected = true
    }
}
