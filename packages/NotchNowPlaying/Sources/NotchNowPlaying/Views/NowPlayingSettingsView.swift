//
//  NowPlayingSettingsView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// Now Playing's settings under its switch. Each toggle saves only its own key, so a
/// setting the user never touched keeps following its default.
struct NowPlayingSettingsView: View {
    let controller: NowPlayingController
    let save: (_ setting: NowPlayingSetting, _ value: Bool) -> Void
    var saveChoice: (_ choice: NowPlayingChoice, _ value: String) -> Void = { _, _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Hide while paused", isOn: Binding(
                get: { controller.hidesWhilePaused },
                set: {
                    controller.hidesWhilePaused = $0
                    save(.hidesWhilePaused, $0)
                }
            ))
            Toggle("Show the track when it changes", isOn: Binding(
                get: { controller.showsTrackBanner },
                set: {
                    controller.showsTrackBanner = $0
                    save(.showsTrackBanner, $0)
                }
            ))
            Toggle("Tint from the artwork", isOn: Binding(
                get: { controller.tintsFromArtwork },
                set: {
                    controller.tintsFromArtwork = $0
                    save(.tintsFromArtwork, $0)
                }
            ))
            Toggle("Vivid colours", isOn: Binding(
                get: { controller.usesVividColors },
                set: {
                    controller.usesVividColors = $0
                    save(.usesVividColors, $0)
                }
            ))
            .disabled(!controller.tintsFromArtwork)
            .padding(.leading, 12)
            NowPlayingVisualizerSettings(controller: controller, saveChoice: saveChoice)
        }
    }
}

/// Now Playing's stored choices that aren't on or off, by their key under the module's namespace.
public enum NowPlayingChoice: String, CaseIterable, Sendable {
    case visualizerStyle
    case earContent
}

/// Now Playing's stored settings, by their key under the module's defaults namespace.
public enum NowPlayingSetting: String, CaseIterable, Sendable {
    case hidesWhilePaused
    case showsTrackBanner
    case tintsFromArtwork
    case usesVividColors
}
