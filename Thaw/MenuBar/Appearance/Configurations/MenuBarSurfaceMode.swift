//
//  MenuBarSurfaceMode.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// A glass or material surface can override the surrounding appearance without changing its window.
nonisolated enum MenuBarSurfaceMode: String, CaseIterable {
    case system
    case light
    case dark
    case menuBarIcons

    var localized: LocalizedStringResource {
        switch self {
        case .system: "Follow system"
        case .light: "Light"
        case .dark: "Dark"
        case .menuBarIcons: "Match menu bar icons"
        }
    }

    /// A clear override lets AppKit and SwiftUI keep following the system, including contrast changes.
    @MainActor
    func scheme(iconShade: MenuBarIconShade?, sample: CGColor?) -> ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        case .menuBarIcons:
            (iconShade ?? sample.flatMap { ForegroundContrast.relativeLuminance(of: $0) }.map(MenuBarIconShade.estimated))
                .map { $0 == .dark ? .light : .dark }
        }
    }

    @MainActor
    static func appearance(_ scheme: ColorScheme?) -> NSAppearance? {
        scheme.flatMap { NSAppearance(named: $0 == .light ? .aqua : .darkAqua) }
    }
}

nonisolated extension MenuBarAppearancePartialConfiguration {
    /// Older looks let the finish decide. A choice of the user's persists across changes of finish.
    var effectiveBackgroundMode: MenuBarSurfaceMode {
        get { backgroundMode ?? (backgroundKind == .glass && backgroundGlassStyle.followsIconShade ? .menuBarIcons : .system) }
        set { backgroundMode = newValue }
    }

    var effectiveTintMode: MenuBarSurfaceMode {
        get { tintMode ?? (tintKind == .glass && tintGlassStyle.followsIconShade ? .menuBarIcons : .system) }
        set { tintMode = newValue }
    }

    var matchesIcons: Bool {
        ((backgroundKind == .glass || backgroundKind == .material) && effectiveBackgroundMode == .menuBarIcons)
            || ((tintKind == .glass || tintKind == .material) && effectiveTintMode == .menuBarIcons)
    }
}
