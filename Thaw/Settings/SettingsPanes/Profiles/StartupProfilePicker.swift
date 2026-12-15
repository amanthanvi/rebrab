//
//  StartupProfilePicker.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

struct StartupProfilePicker: View {
    let profileManager: ProfileManager
    @Binding var errorMessage: String?
    var remote: SettingsRemote? = .current

    var body: some View {
        ThawPicker(selection: selection) {
            Text("None").tag(nil as UUID?)
            ForEach(profileManager.profiles) { profile in
                Text(verbatim: profile.name).tag(Optional(profile.id))
            }
        } label: {
            ThawRowLabel("Startup profile", detail: "Use this profile when no Focus, Space or display selects one.")
        }
        .settingsSearchAnchor("profiles.startup")
    }

    var selection: Binding<UUID?> {
        Binding {
            StartupProfile.selected(in: profileManager.profiles)?.id
        } set: { value in
            ProfilePageRunner.make(.startup(value), on: profileManager, remote: remote, errorMessage: $errorMessage)
        }
    }
}
