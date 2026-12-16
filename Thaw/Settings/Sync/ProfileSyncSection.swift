//
//  ProfileSyncSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

struct ProfileSyncSection: View {
    let sync: ProfileSync
    let remote: SettingsRemote?
    var chooseFolder: @MainActor () -> URL? = Self.choose

    @State private var operation: UUID?
    @State private var errorMessage: String?
    @State private var restoreID: UUID?

    private var status: ProfileSyncStatus { sync.status }
    private var busy: Bool { operation != nil || status.state == .checking }

    var body: some View {
        ThawSection {
            Text("Sync between Macs")
        } content: {
            Text("Saved item identifiers can include live labels such as meeting titles, even in locked sections. Anyone with access to the sync folder can read them.")
                .font(ThawType.detail)
            if let folder = status.folder {
                controls(folder)
                if let review = status.review {
                    comparison(review).disabled(busy)
                }
            } else {
                HStack {
                    ThawRowLabel(
                        "Keep settings on this Mac",
                        detail: "To sync, choose the same private folder in iCloud Drive or another file provider on each Mac. Review what to share first."
                    )
                    Spacer()
                    Button("Choose Folder…", action: connect)
                        .buttonStyle(.settingsGlass)
                        .disabled(busy)
                }
            }
            if let recovery = status.recovery {
                Button("Restore Previous Settings…") { restoreID = recovery }
                    .buttonStyle(.settingsGlass)
                    .disabled(busy)
            }
            if status.folder == nil, status.state != .off { Text(status.message) }
        } footer: {
            Text("Shared files contain visibility settings, profile names, saved item identifiers, order, pins and spacers. Anyone with folder access can read them. Scripts, shortcuts, permissions, groups, custom item names and display settings stay on this Mac. Disconnecting leaves shared history in place.")
        }
        .settingsSearchAnchor("profiles.sync")
        .confirmationDialog("Restore the previous settings?", item: $restoreID, titleVisibility: .visible) { id in
            Button("Restore") { run(.restore(id)) }
            Button("Cancel", role: .cancel) { restoreID = nil }
        } message: { _ in
            Text("This restores visibility settings and matching profiles from the last local backup. Added profiles stay. Rebrab backs up your current settings first and turns off automatic sharing.")
        }
        .errorAlert("Couldn’t complete sync", message: $errorMessage)
    }

    @ViewBuilder
    private func controls(_ folder: String) -> some View {
        HStack(spacing: ThawSpacing.base) {
            VStack(alignment: .leading, spacing: ThawSpacing.tight) {
                Label(folder, systemImage: "folder")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(status.message)
                    .font(ThawType.detail)
                if let checked = status.lastChecked {
                    Text("Last checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                        .font(ThawType.footnote)
                        .foregroundStyle(ThawInk.supporting)
                }
            }
            Spacer()
            Button("Sync Now") { run(.check) }
                .buttonStyle(.settingsGlass)
                .disabled(busy)
            Button("Disconnect") { run(.disconnect) }
                .buttonStyle(.settingsGlass)
        }
        Toggle(isOn: Binding(get: { status.automatic }, set: { run(.automatic($0)) })) {
            ThawRowLabel(
                "Share local changes automatically",
                detail: "Check every two minutes while Rebrab runs. After the first sync, publish local edits when the shared version is unchanged. Review incoming edits here."
            )
        }
        .disabled(busy)
    }

    @ViewBuilder
    private func comparison(_ review: UUID) -> some View {
        VStack(alignment: .leading, spacing: ThawSpacing.tight) {
            Text("This Mac")
                .font(ThawType.body.weight(.semibold))
            if status.localNames.isEmpty {
                Text("Visibility settings only")
            } else {
                Text("Visibility settings and profiles including \(status.localNames.formatted(.list(type: .and)))")
            }
            Button("Share This Mac’s Version") { run(.share(review: review)) }
                .buttonStyle(.settingsGlass)
        }
        ForEach(status.choices) { choice in
            VStack(alignment: .leading, spacing: ThawSpacing.tight) {
                Text("Shared on \(choice.date.formatted(date: .abbreviated, time: .standard))")
                    .font(ThawType.body.weight(.semibold))
                if choice.preferencesChanged { Text("Changes visibility settings.") }
                if !choice.additions.isEmpty {
                    Text("Adds \(choice.additions.formatted(.list(type: .and)))")
                }
                if !choice.updates.isEmpty {
                    Text("Updates \(choice.updates.formatted(.list(type: .and)))")
                }
                if choice.preferencesChanged || !choice.additions.isEmpty || !choice.updates.isEmpty {
                    Button("Use Shared Version") { run(.receive(review: review, author: choice.id)) }
                        .buttonStyle(.settingsGlass)
                } else {
                    Text("This Mac already has these settings and profiles.")
                }
            }
        }
        if !status.choices.isEmpty {
            Text("Use Shared Version backs up this Mac, then updates settings and matching profile names. Other profiles stay. No profile is activated. Share This Mac’s Version makes it the new shared version for everyone to review.")
                .font(ThawType.detail)
                .foregroundStyle(ThawInk.supporting)
        }
    }

    private static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a private folder for Rebrab’s sync history. No files are shared until you choose to share.")
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func connect() {
        guard let url = chooseFolder() else { return }
        do {
            run(.connect(try SyncFolder(url)))
        } catch {
            errorMessage = String(localized: "Rebrab couldn’t remember that folder. Choose a local or downloaded folder.")
        }
    }

    private func run(_ action: ProfileSyncAction) {
        let id = UUID()
        operation = id
        Task {
            defer { if operation == id { operation = nil } }
            if let remote {
                do {
                    let _: Bool = try await remote.request(ProfileSyncLink.perform, action, patience: .seconds(60))
                } catch {
                    guard operation == id else { return }
                    errorMessage = String(localized: "Settings couldn’t confirm the result. Check the sync status before trying again.")
                }
            } else {
                await sync.perform(action)
            }
        }
    }
}

private extension ProfileSyncStatus {
    var message: LocalizedStringKey {
        switch state {
        case .off: "Sync is off."
        case .ready: "Select Sync Now to check for changes."
        case .checking: "Checking the sync folder…"
        case .current: "Up to date at the last check."
        case .review: "Review what to share or use on this Mac."
        case .conflict: "Different versions need your review. Choose which changes to keep."
        case .restored: "Previous settings restored. Automatic sharing is off."
        case .offline: "The folder or a file is unavailable. Check your connection, download the folder in Finder, then try again."
        case .invalid: "A profile or sync file is unsupported, invalid or too large. Check the folder and your saved profiles."
        case .duplicate: "Give each profile a unique name before syncing."
        case .changed: "The setup changed. Choose Sync Now to review the latest versions."
        case .backup: "The local backup couldn’t be saved or verified. No changes were applied."
        case .busy: "Wait for the profile or layout change to finish, then try again."
        case .partial: "Sync stopped. Some changes may have been saved. Restore the previous settings before trying again."
        }
    }
}
