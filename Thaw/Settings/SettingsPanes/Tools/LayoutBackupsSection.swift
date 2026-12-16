//
//  LayoutBackupsSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// Layout backups on Troubleshooting › Repair (MB-LAY-017, SET-009): the newest 10 of each ring, each restorable. A restore
/// is one explicit edit through the one writer, and saves the current layout first, so it can be undone by
/// restoring that one.
struct LayoutBackupsSection: View {
    @Environment(AppState.self) private var appState
    /// Bumped by the page after a tool that saves a backup, so the list reloads.
    let refreshToken: Int
    var remote = SettingsRemote.current

    @State private var backups: [LayoutBackups.Entry] = []
    @State private var pendingRestore: LayoutBackups.Entry?
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        ThawSection {
            Text("Layout backups")
        } content: {
            HeldLayoutElsewhereNotice()
            if backups.isEmpty {
                Text("No backups yet. \(Constants.displayName) saves one before it applies a profile, imports, resets, rebuilds or restores your layout, and keeps the newest \(LayoutBackups.keep) of your own changes and the newest \(LayoutBackups.keep) of its automatic ones.")
                    .font(ThawType.detail)
                    .foregroundStyle(ThawInk.supporting)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if let latest = backups.first {
                    Button("Restore Previous Layout…") { pendingRestore = latest }
                        .buttonStyle(.settingsGlass)
                }
                ForEach(backups) { entry in
                    row(for: entry)
                }
                Button("Show Backups in Finder") {
                    NSWorkspace.shared.open(LayoutBackups.directory())
                }
                .buttonStyle(.settingsGlass)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(ThawType.detail)
                    .foregroundStyle(ThawInk.supporting)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            Text("A backup holds which section each item is in and their order. Restoring one moves your items back through the same checks a Layout edit takes; items of apps that aren't running keep their place for when they come back.")
        }
        .settingsSearchAnchor("tools.layoutBackups")
        .disabled(isWorking)
        .task(id: refreshToken) { reload() }
        .confirmationDialog("Restore this layout backup?", item: $pendingRestore, titleVisibility: .visible) { entry in
            Button("Restore") { Task { await restore(entry) } }
            Button("Cancel", role: .cancel) { /* The dialog dismisses itself; cancelling needs no other work. */ }
        } message: { _ in
            Text("Your items go back to the sections and order in this backup. \(Constants.displayName) saves the current layout first, so you can restore your way back.")
        }
        .errorAlert("Couldn’t restore backup", message: $errorMessage, role: .cancel)
    }

    private func row(for entry: LayoutBackups.Entry) -> some View {
        HStack(spacing: ThawSpacing.inset) {
            VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
                Text(entry.backup.created.formatted(date: .abbreviated, time: .shortened))
                    .font(ThawType.body.weight(.semibold))
                Text("\(Self.reasonText(entry.backup.reason)), \(entry.backup.itemCount) items")
                    .font(ThawType.metric)
                    .foregroundStyle(ThawInk.supporting)
            }
            Spacer()
            Button("Restore…") { pendingRestore = entry }
                .buttonStyle(.settingsGlass)
        }
    }

    static func reasonText(_ reason: LayoutBackup.Reason) -> String {
        switch reason {
        case .beforeImport: String(localized: "Before an import")
        case .beforeRestore: String(localized: "Before a restore")
        case .beforeReset: String(localized: "Before a reset")
        case .beforeProfileApply: String(localized: "Before a profile was applied")
        case .beforeRebuild: String(localized: "Before Rebuild Saved Layout")
        }
    }

    private func reload() {
        backups = LayoutBackups.list()
    }

    @MainActor
    private func restore(_ entry: LayoutBackups.Entry) async {
        pendingRestore = nil
        isWorking = true
        statusMessage = nil
        defer {
            isWorking = false
            reload()
        }
        do {
            try await ToolsTasks.perform(.restoreBackup(entry.url), appState: appState, remote: remote, report: { event in
                guard case let ToolsTaskEvent.restored(outcome) = event else { return }
                statusMessage = LayoutBackups.restoreSummary(of: outcome)
                AccessibilityAnnouncements.post(statusMessage ?? "")
            })
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
