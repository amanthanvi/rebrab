//
//  ThawBarAppearanceEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The Thaw Bar's own look, shown on the Thaw Bar pane next to its preview.
struct ThawBarAppearanceEditor: View {
    @Binding var configuration: MenuBarAppearanceConfigurationV2

    private var fillConfiguration: Binding<MenuBarAppearancePartialConfiguration> {
        Binding(
            get: { configuration.thawBarAppearance.fillConfiguration },
            set: { configuration.thawBarAppearance.fillConfiguration = $0 }
        )
    }

    private var isEnabled: Binding<Bool> {
        Binding(
            get: { configuration.thawBarAppearance.overridesMenuBar },
            set: { configuration.setOwnBarLook($0) }
        )
    }

    var body: some View {
        ThawSection("Look") {
            Toggle("Own look", isOn: isEnabled)
                .annotation("Choose a separate appearance for the \(Constants.displayName) Bar. Turn this off to match the menu bar.")
                .settingsSearchAnchor("appearance.barLook")

            if configuration.thawBarAppearance.overridesMenuBar {
                CornersSlider(roundness: $configuration.thawBarAppearance.cornerRoundness)
            }
        }
        if configuration.thawBarAppearance.overridesMenuBar {
            ThawSection {
                Text("Fill")
            } content: {
                UnlabeledAppearanceFillEditor(configuration: fillConfiguration, fillKind: .background)
            }
            ThawSection {
                Text("Tint")
            } content: {
                UnlabeledAppearanceFillEditor(configuration: fillConfiguration, fillKind: .shapeFill, allowsBorderStyle: false)
            } footer: {
                Text("Drawn over the fill.")
            }
        }
    }
}
