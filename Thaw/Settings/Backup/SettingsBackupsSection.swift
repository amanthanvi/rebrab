//
//  SettingsBackupsSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

struct SettingsBackupsSection: View {
    let settings: AppSettings
    let remote: SettingsRemote?

    @State private var entries = [SettingsBackups.Entry]()
    @State private var expanded = false
    @State private var pending: SettingsBackups.Entry?
    @State private var working = false
    @State private var result: String?
    @State private var errorMessage: String?

    var body: some View {
        ThawSection {
            Text("Settings backups")
        } content: {
            HStack {
                if let latest = entries.first {
                    label(latest)
                    Spacer()
                    Button("Restore Previous Settings…") { pending = latest }
                        .buttonStyle(.settingsGlass)
                } else {
                    Text("No settings backups yet.")
                    Spacer()
                }
                Button("Back Up Now") { Task { await run(.save) } }
                    .buttonStyle(.settingsGlass)
            }

            if entries.count > 1 {
                ButtonDisclosure(isExpanded: $expanded, hint: Text("Show earlier settings backups.")) {
                    Text("Earlier backups")
                } content: {
                    ForEach(entries.dropFirst()) { entry in
                        HStack {
                            label(entry)
                            Spacer()
                            Button("Restore…") { pending = entry }
                                .buttonStyle(.settingsGlass)
                        }
                    }
                }
            }

            if let result { Text(result) }
            SettingsTransferControls(settings: settings, remote: remote, working: $working) { await run(.list) }
        } footer: {
            VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
                Text("Rebrab keeps the ten newest settings backups on this Mac, including one before each reset, import and restore. These cover menu bar behavior, visibility, appearance, Search and display settings. Profiles and layout have their own backups. Permissions, scripts, shortcuts, custom images, sync and network access are never restored.")
                Text("Automatic backups replace invalid values with defaults.")
            }
        }
        .settingsSearchAnchor("tools.settingsBackups")
        .disabled(working)
        .task { await run(.list) }
        .confirmationDialog("Restore settings?", item: $pending, titleVisibility: .visible) { entry in
            Button("Restore") { Task { await run(.restore(entry)) } }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { entry in
            Text("Rebrab will back up your current settings, then restore those saved on \(entry.created.formatted(date: .abbreviated, time: .standard)). Spacing takes effect when apps relaunch.")
        }
        .errorAlert("Couldn’t complete the backup action", message: $errorMessage)
    }

    private func label(_ entry: SettingsBackups.Entry) -> some View {
        VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
            switch entry.reason {
            case .manual: Text("Manual backup")
            case .beforeImport: Text("Before a settings or profile import")
            case .beforeReset: Text("Before settings were reset")
            case .beforeRestore: Text("Before settings were restored")
            }
            Text(entry.created.formatted(date: .abbreviated, time: .standard))
                .font(ThawType.detail)
                .foregroundStyle(ThawInk.supporting)
        }
    }

    private func run(_ action: SettingsBackups.Action) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            if let remote {
                entries = try await remote.request(SettingsBackupLink.action, action)
            } else {
                entries = try SettingsBackups(settings: settings).perform(action)
            }
            switch action {
            case .save: result = String(localized: "Settings backup saved.")
            case .restore: result = String(localized: "Settings restored. Your previous settings were backed up.")
            case .list: result = nil
            }
        } catch is CancellationError {
            return
        } catch {
            result = nil
            errorMessage = error.localizedDescription
        }
    }
}
