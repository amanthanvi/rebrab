//
//  MenuBarMaterial.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// How much the Material fill blurs and frosts what is behind the menu bar, from a
/// light haze to an almost opaque frost.
///
/// The five levels follow SwiftUI's material thicknesses. AppKit has no thickness setting, and its
/// named materials differ in tint rather than in how much they frost, so one material is drawn at
/// five opacities, which keeps the levels in order in Light and Dark and over any wallpaper.
nonisolated enum MenuBarMaterialThickness: Int, CaseIterable, Codable, Hashable, Identifiable {
    case ultraThin = 0
    case thin = 1
    case regular = 2
    case thick = 3
    case ultraThick = 4

    var id: Int {
        rawValue
    }

    static let `default` = MenuBarMaterialThickness.regular

    var localized: LocalizedStringResource {
        switch self {
        case .ultraThin: "Ultra Thin"
        case .thin: "Thin"
        case .regular: "Regular"
        case .thick: "Thick"
        case .ultraThick: "Ultra Thick"
        }
    }

    /// The SwiftUI material of the same thickness, for surfaces drawn with SwiftUI.
    var swiftUIMaterial: Material {
        switch self {
        case .ultraThin: .ultraThinMaterial
        case .thin: .thinMaterial
        case .regular: .regularMaterial
        case .thick: .thickMaterial
        case .ultraThick: .ultraThickMaterial
        }
    }

    /// The AppKit material the overlay's blur view uses, the same at every level.
    var visualEffectMaterial: NSVisualEffectView.Material {
        .menu
    }

    /// How opaque the blur view is drawn: the thicker the level, the less of what is behind shows through.
    var effectOpacity: Double {
        switch self {
        case .ultraThin: 0.4
        case .thin: 0.55
        case .regular: 0.7
        case .thick: 0.85
        case .ultraThick: 1
        }
    }

    /// The opacity to draw at: full when the person asked macOS to reduce transparency, since a
    /// see-through frost is what that setting asks apps to avoid.
    func effectOpacity(reducingTransparency: Bool) -> Double {
        reducingTransparency ? 1 : effectOpacity
    }

    /// A stored raw value from a newer build, or a damaged one, reads as the default level
    /// rather than failing the whole appearance.
    init(storedRawValue rawValue: Int) {
        self = Self(rawValue: rawValue) ?? .default
    }

    init(from decoder: any Decoder) throws {
        try self.init(storedRawValue: decoder.singleValueContainer().decode(Int.self))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
