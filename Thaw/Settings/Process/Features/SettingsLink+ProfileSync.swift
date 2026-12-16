//
//  SettingsLink+ProfileSync.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The child picks a folder and displays the comparison. Only the app opens shared files or edits local data.
@MainActor
enum ProfileSyncLink {
    static let status = "profiles.syncStatus"
    static let perform = "profiles.sync"

    static func app(_ sync: ProfileSync) -> SettingsAppFeature {
        SettingsAppFeature(
            statuses: [status: { SettingsLinkPayload.encode(sync.status) }],
            requests: [
                perform: { data in
                    guard let action = SettingsLinkPayload.decode(ProfileSyncAction.self, from: data) else {
                        throw SettingsRequestError.unreadable
                    }
                    await sync.perform(action)
                    return SettingsLinkPayload.encode(true) ?? Data()
                },
            ]
        )
    }

    static func child(_ sync: ProfileSync) -> SettingsChildFeature {
        SettingsChildFeature(statuses: [
            status: { data in
                if let value = SettingsLinkPayload.decode(ProfileSyncStatus.self, from: data) { sync.mirror(value) }
            },
        ])
    }
}
