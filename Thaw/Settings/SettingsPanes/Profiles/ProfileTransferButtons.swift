//
//  ProfileTransferButtons.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The buttons that move profiles in and out of the Profiles page: from a file, from another
/// menu bar app, from the built-in macOS Defaults preset, and to a file.
struct ProfileTransferButtons: View {
    let hasProfiles: Bool
    let importProfiles: () -> Void
    let importFromApp: () -> Void
    let addMacOSDefaults: () -> Void
    let exportProfiles: () -> Void

    var body: some View {
        HStack {
            Spacer()
            button("Import Profiles…", systemImage: "square.and.arrow.down", action: importProfiles)
            button("Import from Another App…", systemImage: "arrow.down.doc", action: importFromApp)
            button("Add macOS Defaults", systemImage: "menubar.rectangle", action: addMacOSDefaults)
                .help("Adds a profile that leaves only macOS's own items in Visible. Apply it to use it.")
            if hasProfiles {
                button("Export Profiles…", systemImage: "square.and.arrow.up", action: exportProfiles)
            }
        }
    }

    private func button(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: ThawSpacing.tight) {
                Image(systemName: systemImage)
                    .frame(width: 14, height: 14)
                Text(title)
            }
        }
        .buttonStyle(.settingsGlass)
    }
}
