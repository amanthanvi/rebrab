//
//  NowPlayingTint.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

/// How Now Playing colours itself from the artwork (NS-MEDIA-006, 016, NS-CAP-004): a tint
/// behind the player from the artwork's average colour, deeper with Vivid, and a glow behind
/// the artwork on the Floating Capsule's pop-out. The decision is pure, so the accessibility
/// fallbacks are tested: Increase Contrast keeps the plain black, and Reduce Transparency draws
/// the tint solid with no glow.
struct NowPlayingTint: Equatable {
    struct RGB: Equatable {
        var red: Double
        var green: Double
        var blue: Double

        var color: Color {
            Color(red: red, green: green, blue: blue)
        }
    }

    /// What the player's background draws.
    enum Fill: Equatable {
        case none
        /// A translucent wash, fading to clear.
        case gradient(RGB)
        /// An opaque colour, for Reduce Transparency.
        case solid(RGB)
    }

    var fill: Fill
    /// The glow behind the artwork, on the Capsule's pop-out only.
    var glow: RGB?

    static let none = NowPlayingTint(fill: .none, glow: nil)

    /// The most a tint's relative luminance may be, so white text on it stays readable.
    static let maxLuminance = 0.3

    static func decide(
        average: RGB?,
        enabled: Bool,
        vivid: Bool,
        onCapsule: Bool,
        reduceTransparency: Bool,
        increaseContrast: Bool
    ) -> NowPlayingTint {
        guard enabled, let average, !increaseContrast else { return .none }
        let base = vivid ? Self.vivid(average) : average
        let tone = readable(base)
        if reduceTransparency {
            // Opaque, and darker still, since nothing shows through it.
            return NowPlayingTint(fill: .solid(scaled(tone, by: 0.6)), glow: nil)
        }
        return NowPlayingTint(fill: .gradient(tone), glow: onCapsule ? base : nil)
    }

    /// The colour with its saturation raised by half and its brightness kept up, for Vivid.
    static func vivid(_ rgb: RGB) -> RGB {
        let maxValue = max(rgb.red, rgb.green, rgb.blue)
        let minValue = min(rgb.red, rgb.green, rgb.blue)
        guard maxValue > 0 else { return rgb }
        let saturation = (maxValue - minValue) / maxValue
        let boosted = min(1, saturation * 1.5)
        let value = max(maxValue, 0.55)
        // Rebuild with the same hue: each channel's place between min and max is kept.
        func channel(_ c: Double) -> Double {
            let position = maxValue == minValue ? 1 : (c - minValue) / (maxValue - minValue)
            return value * (1 - boosted * (1 - position))
        }
        return RGB(red: channel(rgb.red), green: channel(rgb.green), blue: channel(rgb.blue))
    }

    /// The colour darkened, if need be, to `maxLuminance`.
    static func readable(_ rgb: RGB) -> RGB {
        let luminance = luminance(rgb)
        guard luminance > maxLuminance else { return rgb }
        return scaled(rgb, by: maxLuminance / luminance)
    }

    /// Relative luminance, from linear sRGB.
    static func luminance(_ rgb: RGB) -> Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
    }

    private static func scaled(_ rgb: RGB, by factor: Double) -> RGB {
        RGB(red: rgb.red * factor, green: rgb.green * factor, blue: rgb.blue * factor)
    }
}
