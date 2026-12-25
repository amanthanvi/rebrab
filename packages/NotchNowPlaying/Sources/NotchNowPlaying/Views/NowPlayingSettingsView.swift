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
            toggle("Hide while paused", .hidesWhilePaused, \.hidesWhilePaused)
            toggle("Show the track when it changes", .showsTrackBanner, \.showsTrackBanner)
            toggle("Tint from the artwork", .tintsFromArtwork, \.tintsFromArtwork)
            toggle("Vivid colours", .usesVividColors, \.usesVividColors)
                .disabled(!controller.tintsFromArtwork)
                .padding(.leading, 12)
            NowPlayingVisualizerSettings(controller: controller, saveChoice: saveChoice)
        }
    }

    private func toggle(
        _ title: LocalizedStringKey, _ setting: NowPlayingSetting, _ keyPath: ReferenceWritableKeyPath<NowPlayingController, Bool>
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { controller[keyPath: keyPath] },
            set: {
                controller[keyPath: keyPath] = $0
                save(setting, $0)
            }
        ))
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
