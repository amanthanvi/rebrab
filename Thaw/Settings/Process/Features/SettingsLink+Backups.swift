//
//  SettingsLink+Backups.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The host owns the local backup files and edits. A portable export goes to the process that showed
/// the panel. Import bytes use the existing private handoff and every later request names only a token.
@MainActor
enum SettingsBackupLink {
    static let action = "tools.settingsBackup"
    static let transfer = "tools.settingsTransfer"

    static func app(_ settings: AppSettings) -> SettingsAppFeature {
        let session = SettingsTransfer()
        return SettingsAppFeature(requests: [
            action: { data in
                guard let request = SettingsLinkPayload.decode(SettingsBackups.Action.self, from: data) else {
                    throw SettingsRequestError.unreadable
                }
                let entries = try SettingsBackups(settings: settings).perform(request)
                guard let reply = SettingsLinkPayload.encode(entries) else { throw SettingsRequestError.unreadable }
                return reply
            },
            transfer: { data in
                guard let app = settings.appState, let request = SettingsLinkPayload.decode(SettingsTransfer.Action.self, from: data)
                else { throw SettingsRequestError.unreadable }
                let result = try session.perform(request, app: app, handoff: app.settingsProcessHost.currentImportHandoff)
                guard let reply = SettingsLinkPayload.encode(result) else { throw SettingsRequestError.unreadable }
                return reply
            },
        ], processEnded: { session.clear() })
    }
}
