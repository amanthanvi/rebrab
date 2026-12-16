//
//  NowPlayingViews.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// The artwork, or a music note on a dark tile when there is none.
struct NowPlayingArtwork: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.45, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.18), style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The playing track in the notch's right ear (NS-MEDIA-012): its artwork, dimmed while
/// paused. It draws nothing that changes over time, and it reads only what it shows (play
/// state, artwork, label), never `track`, so a stream line that moves the position doesn't
/// redraw it.
struct NowPlayingCompactView: View {
    let controller: NowPlayingController

    var body: some View {
        Group {
            if controller.showsVisualizerInEar {
                NowPlayingVisualizer(style: controller.visualizerStyle, playing: controller.isPlaying)
                    .frame(width: 18, height: 14)
            } else {
                NowPlayingArtwork(image: controller.artworkImage, size: 20)
            }
        }
        .opacity(controller.isPlaying ? 1 : 0.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel(controller.compactLabel)
    }

    static func accessibilityText(for track: NowPlayingTrack) -> String {
        let state = track.isPlaying ? String(localized: "Playing") : String(localized: "Paused")
        return [state, track.title, track.artist].compactMap(\.self).joined(separator: ", ")
    }
}

/// The playing track in the Floating Capsule's pill: the artwork and the title, dimmed while
/// paused. Like the ear, it reads only what changes with the track, never `track` itself.
struct NowPlayingCapsuleView: View {
    let controller: NowPlayingController

    var body: some View {
        HStack(spacing: 6) {
            if controller.showsVisualizerInEar {
                NowPlayingVisualizer(style: controller.visualizerStyle, playing: controller.isPlaying)
                    .frame(width: 16, height: 12)
            } else {
                NowPlayingArtwork(image: controller.artworkImage, size: 18)
            }
            if let title = controller.compactTitle {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .foregroundStyle(.white)
        .opacity(controller.isPlaying ? 1 : 0.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement()
        .accessibilityLabel(controller.compactLabel)
    }
}

/// The banner shown when the track changes (NS-MEDIA-015).
struct NowPlayingBannerView: View {
    let controller: NowPlayingController

    var body: some View {
        HStack(spacing: 12) {
            NowPlayingArtwork(image: controller.artworkImage, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(controller.track?.title ?? "")
                    .font(.headline)
                    .lineLimit(1)
                if let artist = controller.track?.artist {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}
