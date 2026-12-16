//
//  NowPlayingWidgets.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreImage
import NotchCoreUI
import SwiftUI

/// Now Playing's music widget for a side of the tray's Widgets page (NS-SURF-008): the artwork
/// and the title, with the artist unless the side asks for the title alone (NS-SURF-029), the
/// transport where the side shows controls, and a gradient from the artwork where it shows one
/// (NS-SURF-028). Like the ear, it reads only what changes with the track.
struct NowPlayingMusicWidget: View {
    let controller: NowPlayingController
    let style: NotchTrayWidgetStyle
    var activate: @MainActor (WidgetPlayer) -> Void = WidgetPlayer.activate
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    /// The artwork's average colour, read once per artwork.
    @State private var average: NowPlayingTint.RGB?

    var body: some View {
        PlayerWidgetContent(controller: controller, style: style, vinyl: false) { size in
            NowPlayingArtwork(image: controller.artworkImage, size: size)
        }
        .background { WidgetPlayerButton(controller: controller, activate: activate) }
        .background {
            // The side's gradient, with the same colour, Vivid and fallbacks as the player's tint.
            NowPlayingTintFill(fill: NowPlayingTint.decide(
                average: average,
                enabled: style.showsGradient,
                vivid: controller.usesVividColors,
                onCapsule: false,
                reduceTransparency: reduceTransparency,
                increaseContrast: contrast == .increased
            ).fill)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .foregroundStyle(.white)
        .task(id: controller.artworkImage.map(ObjectIdentifier.init)) {
            average = style.showsGradient ? controller.artworkImage.flatMap(NowPlayingArtworkTint.average) : nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(controller.compactLabel)
    }
}

/// Now Playing's vinyl widget (NS-MEDIA-017): the artwork as the label of a record that turns
/// while the track plays, then the title and, unless the side asks for the title alone, the
/// artist. It turns only while playing and while the tray shows it, at most 30 times a second,
/// so it costs nothing once the tray closes or the track pauses.
struct NowPlayingVinylWidget: View {
    let controller: NowPlayingController
    let style: NotchTrayWidgetStyle
    var activate: @MainActor (WidgetPlayer) -> Void = WidgetPlayer.activate

    /// One turn every few seconds, as a record at 33⅓ rpm is too fast to read.
    static let secondsPerTurn: Double = 6

    var body: some View {
        PlayerWidgetContent(controller: controller, style: style, vinyl: true) { size in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: controller.track?.isPlaying != true)) { timeline in
                record.rotationEffect(.degrees(Self.angle(at: timeline.date)))
            }
            .frame(width: 64, height: 64)
            .scaleEffect(size / 64)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        }
        .background { WidgetPlayerButton(controller: controller, activate: activate) }
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(controller.compactLabel)
    }

    /// Grooves around the artwork, which sits in the middle as the label.
    private var record: some View {
        ZStack {
            Circle().fill(Color(white: 0.08))
            ForEach(0 ..< 4) { ring in
                Circle()
                    .stroke(Color.white.opacity(style.showsGradient ? 0.10 : 0.06), lineWidth: 1)
                    .padding(CGFloat(4 + ring * 5))
            }
            NowPlayingArtwork(image: controller.artworkImage, size: 30)
                .clipShape(Circle())
            Circle().fill(Color.black).frame(width: 4, height: 4)
        }
    }

    /// The record's angle at `date`, in degrees within one turn.
    static func angle(at date: Date) -> Double {
        (date.timeIntervalSinceReferenceDate / secondsPerTurn).truncatingRemainder(dividingBy: 1) * 360
    }
}

/// A scripted transport names its destination and explains the Automation grant. Use the
/// whole widget width for that caption, including on the Vinyl side of a two-widget tray.
private struct PlayerWidgetContent<Artwork: View>: View {
    let controller: NowPlayingController
    let style: NotchTrayWidgetStyle
    let vinyl: Bool
    let artwork: (CGFloat) -> Artwork

    private var title: String {
        if let track = controller.track { return track.title }
        if let player = controller.scriptedPlayer { return String(localized: "Waiting for \(player.displayName)") }
        return String(localized: "Nothing playing")
    }

    var body: some View {
        let captioned = style.showsControls && controller.scriptedInstance != nil
        let inline = vinyl && !captioned
        VStack(alignment: .leading, spacing: captioned ? 3 : 8) {
            HStack(spacing: vinyl ? 12 : 10) {
                artwork(captioned ? 34 : vinyl ? 64 : 48)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(inline ? 2 : 1)
                        .allowsHitTesting(false)
                    if !style.showsSimpleTitle, let artist = controller.track?.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                    if style.showsControls, inline {
                        NowPlayingTransport(controller: controller)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if style.showsControls, !inline {
                NowPlayingTransport(controller: controller)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, captioned ? 4 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// The artwork's average colour, for the widget's gradient.
enum NowPlayingArtworkTint {
    /// Thread-safe, and costly to make, so made once.
    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    /// The artwork's average colour.
    static func average(_ image: NSImage) -> NowPlayingTint.RGB? {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(average)
    }

    /// The average of every pixel, from Core Image's one-pixel area average.
    static func average(_ image: CGImage) -> NowPlayingTint.RGB? {
        let input = CIImage(cgImage: image)
        guard !input.extent.isEmpty,
              let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent)]),
              let output = filter.outputImage
        else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return NowPlayingTint.RGB(red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255)
    }
}

/// A tint's background: a wash fading to clear, an opaque colour, or nothing.
struct NowPlayingTintFill: View {
    let fill: NowPlayingTint.Fill

    var body: some View {
        switch fill {
        case .none:
            Color.clear
        case let .gradient(rgb):
            LinearGradient(colors: [rgb.color.opacity(0.65), rgb.color.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        case let .solid(rgb):
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(rgb.color)
        }
    }
}
