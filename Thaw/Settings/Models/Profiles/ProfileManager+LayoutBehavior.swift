//
//  ProfileManager+LayoutBehavior.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ProfileManager {
    func selectWithoutApplying(_ id: UUID?, origin: ActiveProfileOrigin) {
        activeProfileID = id
        let name = profiles.first { $0.id == id }?.name
        ProfileSwitchAnnouncer.postSelection(.init(id: id, name: name), origin: origin)
    }

    /// Makes the profile active without applying it when Thaw starts with the
    /// profile that was active when it quit. See ProfileLaunchGate.
    func keepsLiveLayoutAtLaunch(_ meta: ProfileMetadata) -> Bool {
        guard launchGate.keepsLiveLayout(meta, activeProfileID: activeProfileID) else { return false }
        diagLog.info("Keeping the live layout: \(meta.name) was active when Rebrab quit")
        selectWithoutApplying(meta.id, origin: .launchAdopt)
        return true
    }

    /// keepsLiveLayoutAtLaunch(_:) for the profile with this ID, false when there is none.
    func keepsLiveLayoutAtLaunch(profileID: UUID) -> Bool {
        guard let meta = profiles.first(where: { $0.id == profileID }) else { return false }
        return keepsLiveLayoutAtLaunch(meta)
    }
}
