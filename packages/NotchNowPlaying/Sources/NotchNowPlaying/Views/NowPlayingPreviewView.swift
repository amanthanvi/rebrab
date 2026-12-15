//
//  NowPlayingPreviewView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// Now Playing's preview while the pointer rests on its ear (NS-SURF-018), Bartender's "music
/// hover card": the artwork, the title and artist, and how far through the track it is, on the
/// artwork's tint, deeper with Vivid colours (NS-MEDIA-016). The bar follows the clock once a
/// second while it shows, which is only while the pointer rests.
struct NowPlayingPreviewView: View {
    let controller: NowPlayingController
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var average: NowPlayingTint.RGB?

    var body: some View {
        HStack(spacing: 10) {
            NowPlayingArtwork(image: controller.artworkImage, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(controller.track?.title ?? String(localized: "Nothing playing"))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    NowPlayingVisualizerBadge(controller: controller)
                }
                if let artist = controller.track?.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let track = controller.track, let duration = track.duration, duration > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        ProgressView(value: Self.fraction(track.position(at: timeline.date), of: duration))
                            .progressViewStyle(.linear)
                            .tint(.white)
                    }
                    .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background {
            NowPlayingTintFill(fill: NowPlayingTint.decide(
                average: average,
                enabled: controller.tintsFromArtwork,
                vivid: controller.usesVividColors,
                onCapsule: false,
                reduceTransparency: reduceTransparency,
                increaseContrast: contrast == .increased
            ).fill)
        }
        .foregroundStyle(.white)
        .opacity(controller.isPlaying ? 1 : 0.7)
        .task(id: controller.artworkImage.map(ObjectIdentifier.init)) {
            average = controller.tintsFromArtwork ? controller.artworkImage.flatMap(NowPlayingArtworkTint.average) : nil
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(controller.compactLabel)
    }

    /// How far through the track `position` is, within 0 to 1.
    nonisolated static func fraction(_ position: TimeInterval?, of duration: TimeInterval) -> Double {
        guard let position, duration > 0, position.isFinite else { return 0 }
        return min(max(position / duration, 0), 1)
    }
}
