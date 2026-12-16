//
//  HUDPresenter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import Observation
import SwiftUI

/// What the HUD draws (S10 plan §5).
@MainActor
@Observable
final class HUDModel {
    var part = HUDPart.volume
    /// Nil when no level is known: the bar is indeterminate.
    var level: HUDLevel? = HUDLevel(value: 0)
    /// "Couldn't change": the level is unchanged.
    var failed = false
}

/// Publishes the HUD into the HUD tier on its pinned Surface, and answers the writer whether it's
/// placed before anything changes (S10 plan §3, §5).
@MainActor
final class HUDPresenter {
    let model = HUDModel()
    static let activityKey = "hud"

    private let context: NotchModuleContext
    private let host: HUDHost
    /// The admission generation now; a presentation made under another is refused.
    private let currentGeneration: () -> Int
    /// Whether a HUD on a Surface would be seen now: the session, Quiet the notch and the Island.
    private let mayDraw: (String) -> Bool
    /// How long each part's HUD shows.
    private let seconds: (HUDPart) -> TimeInterval

    init(
        context: NotchModuleContext,
        host: HUDHost,
        currentGeneration: @escaping () -> Int,
        mayDraw: @escaping (String) -> Bool,
        seconds: @escaping (HUDPart) -> TimeInterval
    ) {
        self.context = context
        self.host = host
        self.currentGeneration = currentGeneration
        self.mayDraw = mayDraw
        self.seconds = seconds
    }

    /// Shows the HUD for a change about to be made. Placed means it is on the presentation's
    /// Surface, under the admission it was taken with.
    func present(_ presentation: HUDPresentation) -> HUDPresentOutcome {
        guard presentation.generation == currentGeneration() else { return .unplaced }
        publish(presentation)
        let id = context.activityID(Self.activityKey)
        guard host.isPlaced(id, presentation.surface) else {
            end()
            return .unplaced
        }
        return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
    }

    /// Updates the HUD on screen with what a write did: only while it is still placed on its
    /// Surface. The keeper's generation may have moved since, for reasons that don't hide it.
    func show(_ presentation: HUDPresentation) {
        guard host.isPlaced(context.activityID(Self.activityKey), presentation.surface) else { return }
        publish(presentation)
    }

    /// "Couldn't change" for one request: placed on its own admitted Surface, from idle too, but only
    /// while that Surface can still draw and the session and Focus allow it (council r3 #7). A failure
    /// that arrives after Quiet the notch came on, or the Surface went, shows nothing. It never leans on
    /// an older HUD's placement because the activity ID matches.
    func presentFailure(_ presentation: HUDPresentation) {
        guard mayDraw(presentation.surface) else { return }
        publish(presentation)
    }

    func end() {
        context.end(key: Self.activityKey)
    }

    private func publish(_ presentation: HUDPresentation) {
        model.part = presentation.part
        model.level = presentation.level
        model.failed = presentation.failed
        let now = context.now
        // One HUD activity: a brightness HUD replaces a volume HUD, and each press restarts its time.
        context.publish(Activity(
            id: context.activityID(Self.activityKey),
            interruption: .active,
            lanes: [.overlay],
            createdAt: now,
            expiresAt: now.addingTimeInterval(seconds(presentation.part)),
            hudSurface: presentation.surface
        ))
    }
}

/// The HUD: the kind's symbol and a level bar; a mute shows the muted symbol, and a write that
/// failed shows "couldn't change".
struct HUDView: View {
    let model: HUDModel

    private var symbol: String {
        let level = model.level?.value ?? 0.5
        switch model.part {
        case .volume:
            if model.level?.isMuted == true || model.level?.value == 0 { return "speaker.slash.fill" }
            return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        case .keyboard:
            return "keyboard"
        case .brightness:
            return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        }
    }

    private var label: String {
        let kind = switch model.part {
        case .volume: String(localized: "Volume")
        case .brightness: String(localized: "Brightness")
        case .keyboard: String(localized: "Keyboard backlight")
        }
        if model.failed { return String(localized: "\(kind) couldn't change") }
        guard let level = model.level else { return kind }
        if level.isMuted { return String(localized: "\(kind) muted") }
        return String(localized: "\(kind) \(Int((level.value * 100).rounded())) percent")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 18)
            Group {
                if let level = model.level {
                    ProgressView(value: Double(level.isMuted ? 0 : level.value))
                } else {
                    // No level known: an indeterminate bar.
                    ProgressView()
                }
            }
            .progressViewStyle(.linear)
            .tint(.white)
            .frame(width: 120)
            if let level = model.level {
                if level.isMuted {
                    Text("Muted")
                } else {
                    Text(level.value, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                }
            }
            if model.failed {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isStaticText)
    }
}
