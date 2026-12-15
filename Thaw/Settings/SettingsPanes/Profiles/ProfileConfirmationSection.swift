//
//  ProfileConfirmationSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Whether a profile switch names its profile on the HUD when it's done (PRF-022). Stored in defaults, which the app
/// reads at each switch, so the settings process needs no link to change it. See ProfileSwitchConfirmation.
struct ProfileConfirmationSection: View {
    @AppStorage(Defaults.Key.confirmProfileSwitches.rawValue) private var confirms = Defaults.DefaultValue.confirmProfileSwitches

    var body: some View {
        ThawSection("Confirmation") {
            Toggle(isOn: $confirms) {
                ThawRowLabel(
                    "Show when a profile is applied",
                    detail: "Names the profile on screen after a switch from a shortcut, a trigger, the menu bar or an automatic switch. Switches made here aren’t shown."
                )
            }
            .settingsSearchAnchor("profiles.confirmation")
        }
    }
}
