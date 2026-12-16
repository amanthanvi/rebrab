//
//  ProfileAssociations.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Keeps each display and each Space owned by at most one profile, on a list held in memory.
nonisolated enum ProfileAssociations {
    /// Gives the display to the profile, clearing it from any other profile that held it.
    static func assignDisplay(_ uuid: String?, name: String?, to profileID: UUID, in profiles: inout [ProfileMetadata]) {
        guard let targetIndex = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        if let uuid {
            for index in profiles.indices where profiles[index].associatedDisplayUUID == uuid {
                profiles[index].associatedDisplayUUID = nil
                profiles[index].associatedDisplayName = nil
            }
        }
        profiles[targetIndex].associatedDisplayUUID = uuid
        profiles[targetIndex].associatedDisplayName = uuid != nil ? name : nil
    }

    /// A display can belong to several combinations. Only the exact same set changes hands.
    static func assignDisplaySet(_ set: ProfileDisplaySet?, to profileID: UUID, in profiles: inout [ProfileMetadata]) {
        guard let target = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        if let identifiers = set?.identifiers {
            for index in profiles.indices where profiles[index].associatedDisplaySet?.identifiers == identifiers {
                profiles[index].associatedDisplaySet = nil
            }
        }
        profiles[target].associatedDisplaySet = set
    }

    /// Gives the Space to the profile, clearing it from any other profile that held it.
    static func assignSpace(_ key: String?, name: String?, to profileID: UUID, in profiles: inout [ProfileMetadata]) {
        guard let targetIndex = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        if let key {
            for index in profiles.indices where profiles[index].associatedSpaceKey == key {
                profiles[index].associatedSpaceKey = nil
                profiles[index].associatedSpaceName = nil
            }
        }
        profiles[targetIndex].associatedSpaceKey = key
        profiles[targetIndex].associatedSpaceName = key != nil ? name : nil
    }
}
