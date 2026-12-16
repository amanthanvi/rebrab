//
//  ThawBarAppearanceForeground.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

@MainActor
enum ThawBarAppearanceForeground {
    static func resolve(
        appearance: ResolvedThawBarAppearance,
        sampledInfo: MenuBarAverageColorInfo?,
        adaptiveInfo: MenuBarAverageColorInfo?,
        palette: WallpaperPalette?,
        screen: NSScreen?,
        iconShade: MenuBarIconShade? = nil
    ) -> Color {
        var result = sampledInfo ?? MenuBarAverageColorInfo(
            color: NSColor(Color.defaultLayoutBar).cgColor,
            source: .menuBarWindow
        )
        let adaptive = adaptiveInfo?.color ?? result.color
        let sample = adaptiveInfo?.color ?? sampledInfo?.color
        if appearance.backgroundKind == .glass || appearance.backgroundKind == .material {
            result = surfaceSample(result, scheme: appearance.effectiveBackgroundMode.scheme(iconShade: iconShade, sample: sample), screen: screen)
        }
        result = backgroundSample(result, appearance: appearance, adaptive: adaptive)
        if appearance.tintKind == .glass || appearance.tintKind == .material {
            result = surfaceSample(result, scheme: appearance.effectiveTintMode.scheme(iconShade: iconShade, sample: sample), screen: screen)
        }
        result = tintSample(result, appearance: appearance, adaptive: adaptive, palette: palette)
        return result.isBright(for: screen) ? .black : .white
    }

    /// A deliberately light or dark material sets the starting contrast. A tint or fade can still change it.
    private static func surfaceSample(_ sample: MenuBarAverageColorInfo, scheme: ColorScheme?, screen: NSScreen?) -> MenuBarAverageColorInfo {
        guard let scheme, sample.isBright(for: screen) != (scheme == .light) else { return sample }
        return MenuBarAverageColorInfo(color: scheme == .light ? .white : .black, source: sample.source)
    }

    /// The bar's sample with the background fill composited in.
    private static func backgroundSample(
        _ sample: MenuBarAverageColorInfo,
        appearance: ResolvedThawBarAppearance,
        adaptive: CGColor
    ) -> MenuBarAverageColorInfo {
        switch appearance.backgroundKind {
        case .none, .material:
            // A blur shows what is behind it, so the sampled bar stands for the result.
            sample
        case .solid:
            sample.tinted(by: appearance.backgroundColor, opacity: appearance.backgroundOpacity)
        case .gradient:
            appearance.backgroundGradient.averageColor().map {
                sample.tinted(by: $0, opacity: appearance.backgroundOpacity)
            } ?? sample
        case .adaptive:
            sample.tinted(by: adaptive, opacity: appearance.backgroundOpacity)
        case .glass:
            glassSample(
                sample,
                style: appearance.backgroundGlassFinish,
                colored: appearance.backgroundGlassIsColored,
                color: appearance.backgroundColor,
                opacity: appearance.backgroundOpacity
            )
        }
    }

    /// The sample with the shape fill composited in.
    private static func tintSample(
        _ sample: MenuBarAverageColorInfo,
        appearance: ResolvedThawBarAppearance,
        adaptive: CGColor,
        palette: WallpaperPalette?
    ) -> MenuBarAverageColorInfo {
        switch appearance.tintKind {
        case .noTint, .material:
            sample
        case .solid:
            sample.tinted(by: appearance.tintColor, opacity: appearance.tintOpacity)
        case .gradient:
            appearance.tintGradient.averageColor().map {
                sample.tinted(by: $0, opacity: appearance.tintOpacity)
            } ?? sample
        case .adaptive:
            sample.tinted(by: adaptive, opacity: appearance.tintOpacity)
        case .adaptiveGradient:
            sample.tinted(by: paletteAverage(palette) ?? adaptive, opacity: appearance.tintOpacity)
        case .glass:
            glassSample(
                sample,
                style: appearance.tintGlassFinish,
                colored: appearance.tintGlassIsColored,
                color: appearance.tintColor,
                opacity: appearance.tintOpacity
            )
        }
    }

    private static func paletteAverage(_ palette: WallpaperPalette?) -> CGColor? {
        guard let primary = palette?.primary, let secondary = palette?.secondary,
              let space = CGColorSpace(name: CGColorSpace.displayP3)
        else { return nil }
        return CGColor(colorSpace: space, components: [
            CGFloat((primary.red + secondary.red) / 2),
            CGFloat((primary.green + secondary.green) / 2),
            CGFloat((primary.blue + secondary.blue) / 2),
            1,
        ])
    }

    private static func glassSample(
        _ sample: MenuBarAverageColorInfo,
        style: MenuBarGlassFinish,
        colored: Bool,
        color: CGColor,
        opacity: Double
    ) -> MenuBarAverageColorInfo {
        var result = sample
        if style.usesTint, colored {
            result = result.tinted(by: color, opacity: opacity * style.effectOpacity)
        }
        if style.usesDarkFade {
            // Average alpha of the four stops in MenuBarLiquidGlassFadeView.
            result = result.tinted(by: NSColor.black.cgColor, opacity: 0.5638)
        }
        if style.darkening > 0 {
            result = result.tinted(by: NSColor.black.cgColor, opacity: style.darkening)
        }
        return result
    }
}
