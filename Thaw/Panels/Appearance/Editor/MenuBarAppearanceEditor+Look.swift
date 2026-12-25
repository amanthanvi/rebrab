//
//  MenuBarAppearanceEditor+Look.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The editor's controls for the classic look, separate pills, saved colors and screen corners.
extension MenuBarAppearanceEditor {
    /// Corners are global across displays, unlike the per-appearance and per-Space menu bar look.
    var screenCornersSection: some View {
        @Bindable var corners = appState.settings.appearance
        return ThawSection {
            Text("Screen corners")
        } content: {
            Toggle("Round screen corners", isOn: $corners.roundScreenCorners)
                .settingsSearchAnchor("appearance.roundScreenCorners")
            if corners.roundScreenCorners {
                LabeledContent("Radius") {
                    ThawSlider(value: $corners.screenCornerRadius, in: 4 ... 24, step: 1) {
                        Text("\(Int(corners.screenCornerRadius)) pt").monospacedDigit()
                    }.frame(maxWidth: 360)
                }
            }
        } footer: {
            Text("Draws black over the corners of every display, so they look rounded.")
        }
    }

    var colorPalettesSection: some View {
        @Bindable var appearance = appState.settings.appearance
        return ColorPalettesSection(
            palettes: $appearance.colorPalettes,
            canFillShape: hasShape,
            use: { useSavedColor($0, in: $1) }
        )
    }

    /// Puts a saved color in the fill it was sent to, as a solid color, keeping the fill's opacity.
    func useSavedColor(_ color: SavedColor, in target: AppearanceFillKind) {
        var partial = editedPartialConfiguration.wrappedValue
        switch target {
        case .shapeFill:
            partial.tintKind = .solid
            partial.tintUsesAccentColor = false
            partial.tintColor = color.cgColor
        case .background:
            partial.backgroundKind = .solid
            partial.backgroundUsesAccentColor = false
            partial.backgroundColor = color.cgColor
        }
        editedPartialConfiguration.wrappedValue = partial
    }

    var perSpaceControls: some View {
        LabeledContent("This Space") {
            VStack(alignment: .trailing, spacing: ThawSpacing.tight) {
                if appearanceManager.activeSpaceHasOverride {
                    Button("Stop Using Own Look") {
                        appearanceManager.removeOverrideForActiveSpace()
                    }
                } else {
                    Button("Give This Space Its Own Look") {
                        appearanceManager.saveOverrideForActiveSpace()
                    }
                }
                if appearanceManager.spaceOverrides.count > 1 {
                    Button("Remove from All \(appearanceManager.spaceOverrides.count) Spaces") {
                        appearanceManager.removeAllSpaceOverrides()
                    }
                }
            }
        }
        .annotation("A Space with its own look shows your edits only there. Every other Space keeps the shared look.")
    }

    var classicLookButton: some View {
        ClassicLookButton(appearanceManager: appearanceManager)
    }

    @ViewBuilder
    var separatePillsToggle: some View {
        if configuration.shapeKind == .split {
            Toggle("Separate pills at spacers", isOn: $appearanceManager.editedConfiguration.separatesPills)
                .settingsSearchAnchor("appearance.separatesPills")
                .annotation("Gives each run of icons between spacers its own pill. Add spacers in Layout.")
            Toggle("Separate pills for groups", isOn: $appearanceManager.editedConfiguration.separatesGroups)
                .settingsSearchAnchor("appearance.separatesGroups")
                .annotation("Outlines each group of adjacent icons, including icons from the same app.")
        }
    }
}

/// Applies the classic look after a confirmation, since it replaces the look in every mode.
private struct ClassicLookButton: View {
    @Bindable var appearanceManager: MenuBarAppearanceManager
    @State private var isConfirmationPresented = false

    private var configuration: MenuBarAppearanceConfigurationV2 { appearanceManager.editedConfiguration }

    var body: some View {
        Button("Use Classic Look…") {
            isConfirmationPresented = true
        }
        .disabled(configuration.isClassicLook)
        .settingsSearchAnchor("appearance.classicLook")
        .annotation("A frosted, translucent bar across the whole width, like the menu bar before macOS Tahoe.")
        .alert("Use the Classic Look?", isPresented: $isConfirmationPresented) {
            Button("Cancel", role: .cancel) { /* The alert dismisses itself; cancelling needs no other work. */ }
            Button("Use Classic Look", role: .destructive) {
                appearanceManager.editedConfiguration = configuration.applyingClassicLook()
            }
        } message: {
            Text("This replaces the current shape and the fills in every mode, Light, Dark and shared. This can’t be undone.")
        }
    }
}
