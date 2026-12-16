//
//  ProfileMetadata.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Lightweight struct for listing profiles without loading full data.
nonisolated struct ProfileMetadata: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var createdAt: Date
    var modifiedAt: Date
    /// Replacement can keep both identity and timestamp. This token also reaches the Settings list mirror.
    var replacementID: UUID?
    /// The display whose active menu bar switches to this profile.
    var associatedDisplayUUID: String?
    /// The cached display name, used when the display is disconnected.
    var associatedDisplayName: String?
    /// An independent, exact combination of connected displays. Absent in older manifests.
    var associatedDisplaySet: ProfileDisplaySet?
    /// The reboot-stable key of the Space this profile auto-activates for,
    /// or nil if manual-only. See Bridging.getSpacePersistentKeys().
    var associatedSpaceKey: String?
    /// The user-facing label for the associated Space. Spaces have no system
    /// name, so this is the label current when the association was made.
    var associatedSpaceName: String?
    /// Whether drags and Layout edits are saved into this profile while it is
    /// active. Nil in manifests written before the switch, which reads as on.
    var keepsLayoutChangesSetting: Bool?
    /// Whether Thaw applies this profile's layout again when it starts with
    /// the profile already active. Nil reads as off.
    var reappliesAtLaunchSetting: Bool?
    /// The local startup choice. Absent from older manifests, duplicates and exported profiles.
    var isStartupProfile: Bool?
    /// Whether the profile carries a notch arrangement. Nil in older manifests: it doesn't.
    var includesNotch: Bool?
    /// Whether a writer has checked the profile's notch metadata.
    var notchMetadataInspected: Bool?

    var keepsLayoutChanges: Bool {
        keepsLayoutChangesSetting ?? true
    }

    var reappliesAtLaunch: Bool {
        reappliesAtLaunchSetting ?? false
    }
}
