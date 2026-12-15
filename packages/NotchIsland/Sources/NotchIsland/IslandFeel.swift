//
//  IslandFeel.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// How the Island's body is painted (NS-SURF-012): solid black always, or black while
/// collapsed with glass under the open tray. The band across the bar, where the hardware notch
/// and the ears are, stays black either way, so no glass shows around the camera housing.
public enum IslandAppearance: String, CaseIterable, Sendable {
    case black
    case blackToGlass
}

/// The display options that keep the Island solid black whatever the appearance says.
public struct IslandDisplayOptions: Equatable, Sendable {
    public var reduceTransparency: Bool
    public var increaseContrast: Bool

    public init(reduceTransparency: Bool, increaseContrast: Bool) {
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
    }

    /// What the system says now.
    @MainActor
    public static func current() -> IslandDisplayOptions {
        let workspace = NSWorkspace.shared
        return IslandDisplayOptions(
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast
        )
    }

    /// Whether glass may be drawn at all.
    public var allowsGlass: Bool {
        !reduceTransparency && !increaseContrast
    }
}

/// The Island's appearance and hover haptic settings, and the haptic's state, kept out of the
/// controller. The controller owns one (`IslandController.feel`).
@MainActor
public final class IslandFeel {
    /// How the body is painted (NS-SURF-012). Black by default.
    public var appearance = IslandAppearance.black {
        didSet { if appearance != oldValue { onAppearanceChange() } }
    }

    /// The display options that keep the body black; the app reads them from the system and
    /// refreshes them when it says they changed. Tests set them.
    public var displayOptions = IslandDisplayOptions(reduceTransparency: false, increaseContrast: false) {
        didSet { if displayOptions != oldValue { onAppearanceChange() } }
    }

    /// Whether a pointer reaching the notch gives a haptic tap (NS-SURF-024). Off by default.
    public var hoverHaptics = false

    /// Whether the open tray shows glass.
    var drawsGlass: Bool {
        appearance == .blackToGlass && displayOptions.allowsGlass
    }

    /// Set by the controller: repaints every unit.
    var onAppearanceChange: () -> Void = {
        // The controller sets this.
    }

    /// The haptic itself; tests count it.
    var performHaptic: () -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// The clock the haptic's cooldown reads; tests inject one.
    var now: () -> ContinuousClock.Instant = { .now }
    /// Whether a mouse button is held now; tests inject it.
    var mouseButtonHeld: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    private var gate = HoverHapticGate()

    nonisolated init() {
        // Nothing to set up: every setting starts at its default.
    }

    /// A unit's pointer entered it. Taps only for a real entry (see HoverHapticGate).
    func pointerEntered(moved: Bool, dragging: Bool) {
        let tap = gate.shouldTap(
            enabled: hoverHaptics,
            pointerMoved: moved,
            mouseButtonHeld: mouseButtonHeld(),
            dragging: dragging,
            now: now()
        )
        if tap {
            performHaptic()
        }
    }
}

/// When a pointer reaching the notch gives a haptic tap (NS-SURF-024). Pure, for tests.
///
/// Only a real entry counts: the pointer moved into the Island, not an ear, a banner or a
/// programmatic open appearing under a resting pointer. It stays silent while a mouse button
/// is held or a drag is over the Island, so a file dragged to the Shelf doesn't buzz, and it
/// waits a cooldown between taps.
struct HoverHapticGate {
    static let cooldown: Duration = .seconds(1.5)

    private var lastTap: ContinuousClock.Instant?

    mutating func shouldTap(
        enabled: Bool,
        pointerMoved: Bool,
        mouseButtonHeld: Bool,
        dragging: Bool,
        now: ContinuousClock.Instant
    ) -> Bool {
        guard enabled, pointerMoved, !mouseButtonHeld, !dragging else { return false }
        if let lastTap, now - lastTap < Self.cooldown {
            return false
        }
        lastTap = now
        return true
    }
}

/// The open tray's glass: the desktop behind it, blurred and darkened, below the bar's band.
/// The band itself is left to the body's black fill, so the notch's camera housing and the ears
/// stay black.
struct IslandGlass: View {
    let barHeight: CGFloat
    let height: CGFloat

    var body: some View {
        IslandVisualEffect()
            .overlay(Color.black.opacity(0.35))
            .frame(height: max(0, height - barHeight))
            .frame(maxHeight: .infinity, alignment: .bottom)
            .frame(height: height)
    }
}

private struct IslandVisualEffect: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_: NSVisualEffectView, context _: Context) {
        // Nothing changes after creation.
    }
}
