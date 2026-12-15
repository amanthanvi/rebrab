//
//  HUDAdmission.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The Island's answer to "can a HUD be seen now on this display?" (S10 plan §4). It covers only
/// what the Island knows: its unit, the bar's visibility, the tray, the Capsule's pill and what
/// holds the tray shut. The HUDs module adds the rest (Quiet the notch, the lock, the console,
/// secure input) and the answer's lifetime. Anything but `admitted` means the key passes.
public enum HUDAdmission: Equatable, Sendable {
    /// A HUD published for `surface` will be seen. `generation` changes whenever the Island's
    /// Surfaces do, so a HUD or a write carrying an older one is rejected.
    case admitted(surface: String, generation: Int)
    case refused(HUDRefusal)
    /// Not known yet, as while the bar's visibility is still being rechecked. Means pass.
    case unknown

    /// The Surface a HUD may be published for, if admitted.
    public var surface: String? {
        if case let .admitted(surface, _) = self { surface } else { nil }
    }
}

/// Why the Island won't show a HUD.
public enum HUDRefusal: String, Sendable {
    /// No target display, or no Island on it.
    case noTarget
    /// The bar isn't shown there: full screen, or an auto-hidden bar.
    case notShown
    /// The tray is open there, or opening.
    case trayOpen
    /// Something holds the tray shut: the safe-mode hold, Quick Search or the Rebrab Bar.
    case blocked
    /// The Floating Capsule's pill isn't on screen.
    case pillHidden
}
