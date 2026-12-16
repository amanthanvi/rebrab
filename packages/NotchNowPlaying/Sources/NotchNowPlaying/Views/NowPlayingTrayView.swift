//
//  NowPlayingTrayView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// Now Playing's page in the expanded tray: artwork, title and artist, the scrubber and the
/// transport (NS-MEDIA-002, 003, 005), or a clear state when there is nothing to show
/// (NS-MEDIA-013). The position ticks once a second only while the tray shows.
struct NowPlayingTrayView: View {
    let controller: NowPlayingController
    @Environment(\.notchSurface) private var surface
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    /// The artwork's average colour, read once per artwork.
    @State private var average: NowPlayingTint.RGB?

    var body: some View {
        content
            .task(id: controller.artworkImage.map(ObjectIdentifier.init)) {
                average = controller.tintsFromArtwork ? controller.artworkImage.flatMap(NowPlayingArtworkTint.average) : nil
            }
    }

    private var tint: NowPlayingTint {
        NowPlayingTint.decide(
            average: average,
            enabled: controller.tintsFromArtwork,
            vivid: controller.usesVividColors,
            onCapsule: surface == .capsule,
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased
        )
    }

    @ViewBuilder private var content: some View {
        switch controller.phase {
        case .playing, .paused:
            player
        case .nothingPlaying:
            if let instance = controller.scriptedInstance {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Waiting for \(instance.player.displayName)", systemImage: "music.note")
                        .font(.headline)
                        .help(Self.scriptedDetail(instance.player))
                    NowPlayingTransport(controller: controller)
                }
                .padding(.horizontal, 8)
                .foregroundStyle(.white)
            } else {
                NowPlayingStateMessage(
                    symbol: "music.note",
                    title: String(localized: "Nothing playing"),
                    detail: String(localized: "Play something in any app and it shows here.")
                )
            }
        case .playerMissing:
            NowPlayingStateMessage(
                symbol: "exclamationmark.triangle",
                title: String(localized: "Player missing"),
                detail: Self.missingDetail(controller.missingReason)
            )
        }
    }

    /// On the scripted route, what shows comes from the player's own announcements.
    static func scriptedDetail(_ player: ScriptedPlayer?) -> String {
        let name = player?.displayName ?? String(localized: "\(ScriptedPlayer.music.displayName) or \(ScriptedPlayer.spotify.displayName)")
        return String(localized: "Rebrab can't read the system's Now Playing, so it follows \(name) directly. It shows here when \(name) plays or changes track.")
    }

    /// The scrubber needs a length and a position. Music's announcement has no position, so
    /// on the scripted route Music shows none rather than a scrubber stuck at 0:00.
    static func showsScrubber(_ track: NowPlayingTrack?) -> Bool {
        guard let duration = track?.duration, duration > 0 else { return false }
        return track?.elapsed != nil
    }

    static func missingDetail(_ reason: NowPlayingController.MissingReason?) -> String {
        switch reason {
        case .routeClosed:
            String(localized: "macOS stopped sharing what plays. Open \(ScriptedPlayer.music.displayName) or \(ScriptedPlayer.spotify.displayName) to control it directly.")
        case .adapterGaveUp, .noAdapter, nil:
            String(localized: "Rebrab can't read what plays right now. Open \(ScriptedPlayer.music.displayName) or \(ScriptedPlayer.spotify.displayName) to control it directly.")
        }
    }

    private var player: some View {
        let seekable = Self.showsScrubber(controller.track)
        // Leave room for the permission caption under the scrubber in a multi-page tray.
        let compact = seekable && controller.scriptedInstance != nil
        let heading = compact ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        return HStack(alignment: .center, spacing: 16) {
            NowPlayingArtwork(image: controller.artworkImage, size: 96)
                .background {
                    // The Capsule's pop-out: the artwork glows in its own colour (NS-CAP-004).
                    if let glow = tint.glow {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(glow.color)
                            .blur(radius: 22)
                            .opacity(0.7)
                    }
                }
            VStack(alignment: .leading, spacing: compact ? 3 : 8) {
                heading {
                    HStack(spacing: 8) {
                        Text(controller.track?.title ?? "")
                            .font(.headline)
                            .lineLimit(1)
                        NowPlayingVisualizerBadge(controller: controller, color: tint.glow?.color ?? .white)
                    }
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if seekable {
                    NowPlayingScrubber(controller: controller)
                }
                NowPlayingTransport(controller: controller)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, compact ? 2 : 8)
        .background { NowPlayingTintFill(fill: tint.fill) }
    }

    private var subtitle: String {
        [controller.track?.artist, controller.track?.album].compactMap(\.self).joined(separator: " · ")
    }

    /// System Settings › Privacy & Security › Automation.
    static let automationSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
}

/// The position and length, with a slider that seeks where the route allows it. A drag
/// seeks once, where it ends; values set without a drag, as VoiceOver and the keyboard do,
/// seek once they stop changing for `settle`, so a run of steps is one seek. When the
/// scrubber goes away, only a settle still waiting is dropped; a seek already sent lands.
struct NowPlayingScrubber: View {
    static let settle: Duration = .milliseconds(300)

    let controller: NowPlayingController
    @State private var seeker: ScrubberSeeker

    init(controller: NowPlayingController) {
        self.controller = controller
        _seeker = State(initialValue: ScrubberSeeker.wired(to: controller, settle: Self.settle))
    }

    var body: some View {
        // Ticks once a second only while the track plays and no drag holds the position.
        TimelineView(SecondTicks(ticking: controller.isPlaying && !seeker.isDragging)) { context in
            let rendered = seeker.render(position: controller.track?.position(at: context.date) ?? 0, duration: controller.track?.duration ?? 0)
            let duration = rendered.duration
            let position = rendered.position
            VStack(spacing: 2) {
                NowPlayingSeekSlider(
                    rendered: rendered,
                    seeker: seeker,
                    enabled: controller.canSeek && !controller.scriptedAutomationDenied,
                    label: NowPlayingControlName.position.label(in: rendered.target?.press.destinationName),
                    description: Self.time(position)
                )
                HStack {
                    Text(Self.time(position))
                    Spacer()
                    Text(Self.time(duration))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .onDisappear { seeker.cancel() }
    }

    static func time(_ seconds: TimeInterval) -> String {
        let total = Int(NowPlayingTrack.clamp(seconds, to: NowPlayingTrack.times).rounded(.down))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Once a second while `ticking`, else a single entry: the scrubber's position moves only
/// while the track plays and no drag holds it. One schedule type either way, so the slider
/// keeps its identity, and its drag, when ticking changes.
struct SecondTicks: TimelineSchedule {
    let ticking: Bool

    func entries(from startDate: Date, mode _: TimelineScheduleMode) -> AnyIterator<Date> {
        var next: Date? = startDate
        let ticking = ticking
        return AnyIterator {
            defer { next = ticking ? next?.addingTimeInterval(1) : nil }
            return next
        }
    }
}

/// A centered symbol, title and explanation for a state with no track.
struct NowPlayingStateMessage: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
