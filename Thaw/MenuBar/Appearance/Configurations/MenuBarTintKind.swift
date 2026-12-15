//
//  MenuBarTintKind.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

/// A type that specifies how the menu bar is tinted.
nonisolated enum MenuBarTintKind: Int, CaseIterable, Identifiable {
    case noTint = 0
    case solid = 1
    case gradient = 2
    case glass = 3
    /// The menu bar is tinted with an adaptive color from the desktop wallpaper.
    case adaptive = 4

    /// The menu bar is tinted with a gradient built from the desktop
    /// wallpaper's two most dominant colors.
    case adaptiveGradient = 5

    /// The menu bar is tinted with a blur of what is behind it, at a chosen thickness.
    case material = 6

    var id: Int {
        rawValue
    }

    /// Whether the tint is derived from the desktop wallpaper, and so needs
    /// the wallpaper sampled to render at all.
    var isAdaptive: Bool {
        switch self {
        case .adaptive, .adaptiveGradient: true
        case .noTint, .solid, .gradient, .glass, .material: false
        }
    }

    /// Whether the fill is a view of its own above the bar's drawing, which then has to carry the
    /// border itself, since the bar's drawing sits beneath it.
    var drawsOwnSurface: Bool {
        self == .glass || self == .material
    }

    var localized: LocalizedStringKey {
        switch self {
        case .noTint: "None"
        case .solid: "Solid"
        case .gradient: "Gradient"
        case .glass: "Glass"
        case .adaptive: "Adaptive"
        case .adaptiveGradient: "Adaptive Gradient"
        case .material: "Material"
        }
    }
}

nonisolated extension MenuBarTintKind: Codable {
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(Int.self)
        guard let value = MenuBarTintKind(rawValue: rawValue) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid MenuBarTintKind: \(rawValue)"
            )
        }
        self = value
    }
}
