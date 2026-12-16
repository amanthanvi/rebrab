//
//  Bartender7Styling.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import ThawUI

/// Reads Bartender's menu bar styling and turns it into a Rebrab appearance.
///
/// Bartender 7.2.1 keeps one styling per Space in MenuBarColoring-SpaceSettings
/// (JSON keyed by Space UUID, each with a color list, border, shadow, rounding,
/// pill and notch choices) and an older single style in MenuBarStyle and
/// stored_style (JSON with a color list, a base style, a shape and flags).
nonisolated struct Bartender7Styling: Equatable {
    nonisolated struct Stop: Equatable {
        var red: Double
        var green: Double
        var blue: Double
        var alpha: Double
        var location: Double
    }

    var colors: [Stop] = []
    var hasShadow = false
    var borderWidth = 0.0
    var borderColor: Stop?
    var isRounded = false
    var roundsBottomOnly = false
    var separatesPills = false

    /// The most color stops read from one style.
    static let maxStops = ThawGradient.editorStopLimit

    static let keys: Set<String> = ["MenuBarColoring-SpaceSettings", "MenuBarStyle", "stored_style", "MenuBarShape", "SeperatePills"]

    /// The styling to import and what the report should say about it.
    static func read(domain: [String: Any]) -> (styling: Self?, report: Bartender7ImportReport) {
        var report = Bartender7ImportReport()
        let spaces = (Bartender7Values.dictionary(domain["MenuBarColoring-SpaceSettings"]) ?? [:])
            .sorted { $0.key < $1.key }
            .prefix(Bartender7Values.maxListCount)
            .compactMap { Bartender7Values.dictionary($0.value) }
        let styles = spaces.compactMap { Bartender7Values.dictionary($0["menuBarStyling"]) }
        let perSpace = supportedStyles(styles, report: &report)
        if !perSpace.isEmpty {
            let distinct = perSpace.map(\.0).reduce(into: [Self]()) { if !$0.contains($1) { $0.append($1) } }
            let chosen = perSpace.first { $0.1 }?.0 ?? distinct[0]
            if distinct.count > 1 {
                report.notImported(.styling, "MenuBarColoring-SpaceSettings", reason: .spaceStyle)
            }
            return (chosen, report)
        }
        // stored_style is Bartender's copy of MenuBarStyle; MenuBarShape and SeperatePills repeat two of its fields.
        let legacy = Bartender7Values.dictionary(domain["MenuBarStyle"]) ?? Bartender7Values.dictionary(domain["stored_style"])
        guard var styling = legacy.map(legacyStyle) else { return (nil, report) }
        if let shape = Bartender7Values.string(domain["MenuBarShape"]) {
            styling.isRounded = shape != "bar"
        }
        styling.separatesPills = styling.separatesPills || Bartender7Values.bool(domain["SeperatePills"]) == true
        return (styling, report)
    }

    /// A display-only flag must not turn into a blank style that clears the user's colors.
    /// Report each unsupported request once, including when it occurs on another Space.
    private static func supportedStyles(
        _ styles: [[String: Any]],
        report: inout Bartender7ImportReport
    ) -> [(Self, Bool)] {
        if styles.contains(where: { Bartender7Values.bool($0["hiddenInactiveMenuBar"]) == true }) {
            report.notImported(.styling, "hiddenInactiveMenuBar", reason: .inactiveDisplayItems)
        }
        if styles.contains(where: { Bartender7Values.bool($0["hideNotch"]) == true }) {
            report.notImported(.styling, "hideNotch", reason: .noEquivalent)
        }
        let supported: Set<String> = [
            "backgroundColors", "borderThickness", "borderColor", "roundedMenuBar", "roundedCorners", "seperatePills", "shadow",
        ]
        return styles.compactMap { style in
            guard !supported.isDisjoint(with: style.keys) else { return nil }
            return (perSpace(style), Bartender7Values.bool(style["defaultForNewSpace"]) ?? false)
        }
    }

    private static func perSpace(_ stored: [String: Any]) -> Self {
        var styling = Self()
        styling.colors = (Bartender7Values.array(stored["backgroundColors"]) ?? []).prefix(maxStops).compactMap { element in
            let entry = Bartender7Values.dictionary(element)
            return stop(entry?["color"], location: Bartender7Values.double(entry?["location"]) ?? 0)
        }
        styling.hasShadow = Bartender7Values.bool(stored["shadow"]) ?? false
        styling.borderWidth = Bartender7Values.double(stored["borderThickness"]) ?? 0
        styling.borderColor = stop(stored["borderColor"], location: 0)
        styling.isRounded = (Bartender7Values.bool(stored["roundedMenuBar"]) ?? false) || (Bartender7Values.double(stored["roundedCorners"]) ?? 0) > 0
        styling.separatesPills = Bartender7Values.bool(stored["seperatePills"]) ?? false
        styling.roundsBottomOnly = styling.isRounded && Bartender7Values.bool(stored["roundTopOfMenuBar"]) == false
        return styling
    }

    private static func legacyStyle(_ stored: [String: Any]) -> Self {
        var styling = Self()
        styling.colors = (Bartender7Values.array(stored["colors"]) ?? []).prefix(maxStops).compactMap { element in
            let entry = Bartender7Values.dictionary(element)
            return stop(entry?["color"], location: Bartender7Values.double(entry?["location"]) ?? 0)
        }
        styling.hasShadow = Bartender7Values.bool(stored["shadow"]) ?? false
        styling.isRounded = Bartender7Values.string(stored["shape"]).map { $0 != "bar" } ?? false
        styling.separatesPills = Bartender7Values.bool(stored["seperatePills"]) ?? false
        return styling
    }

    /// A color written either as red, green, blue and alpha fields or as a
    /// four-number list. Lists above 1 are taken as 0 to 255.
    private static func stop(_ value: Any?, location: Double) -> Stop? {
        if let fields = Bartender7Values.dictionary(value) {
            let components = ["red", "green", "blue", "alpha"].map { Bartender7Values.double(fields[$0]) }
            guard let red = components[0], let green = components[1], let blue = components[2] else { return nil }
            return Stop(red: red, green: green, blue: blue, alpha: components[3] ?? 1, location: location)
        }
        let numbers = (Bartender7Values.array(value) ?? []).compactMap(Bartender7Values.double)
        guard numbers.count == 4 else { return nil }
        let scale = numbers.contains { $0 > 1 } ? 255.0 : 1.0
        return Stop(red: numbers[0] / scale, green: numbers[1] / scale, blue: numbers[2] / scale, alpha: numbers[3] / scale, location: location)
    }
}

// MARK: - Rebrab appearance

nonisolated extension Bartender7Styling {
    /// The base appearance with Bartender's tint, border, shadow and shape laid
    /// over it. Margins, insets, shape sizes, the Rebrab Bar's own look and
    /// whether colors follow light and dark mode stay as the base has them.
    /// Fully transparent colors count as no tint, which is how Bartender shows "off".
    func appearance(over base: MenuBarAppearanceConfigurationV2, report: inout Bartender7ImportReport) -> MenuBarAppearanceConfigurationV2 {
        var configuration = base
        configuration.staticConfiguration = overlay(base.staticConfiguration)
        configuration.lightModeConfiguration = overlay(base.lightModeConfiguration)
        configuration.darkModeConfiguration = overlay(base.darkModeConfiguration)
        // A tint, border or shadow on a shape-less bar would be invisible. Keep the
        // user's background behind it, with square ends for a rectangular imported bar.
        configuration.separatesPills = separatesPills
        configuration.separatesGroups = separatesPills
        if separatesPills {
            configuration.shapeKind = .split
        } else if isRounded {
            configuration.shapeKind = .full
            if !configuration.fullShapeInfo.hasRoundedShape {
                configuration.fullShapeInfo = .defaultValue
            }
            configuration.fullShapeInfo.roundsBottomOnly = roundsBottomOnly
        } else {
            let fill = configuration.staticConfiguration
            configuration.shapeKind = fill.tintKind != .noTint || fill.hasBorder || fill.hasShadow ? .full : .noShape
            configuration.fullShapeInfo = MenuBarFullShapeInfo(leadingEndCap: .square, trailingEndCap: .square, roundness: 0)
        }
        report.imported(.styling, .literal("menu bar color, border and shadow"))
        if separatesPills || isRounded {
            report.imported(.styling, .literal("menu bar shape"), note: "Rebrab's closest shape; corner sizes stay as Rebrab has them")
        }
        return configuration
    }

    private func overlay(_ base: MenuBarAppearancePartialConfiguration) -> MenuBarAppearancePartialConfiguration {
        var partial = base
        partial.tintUsesAccentColor = false
        // A transparent stop beside a visible one defines a fade. Drop the whole
        // list only when the entire gradient is transparent.
        let visible = colors.contains { $0.alpha > 0 } ? colors.sorted { $0.location < $1.location } : []
        switch visible.count {
        case 0:
            partial.tintKind = .noTint
        case 1:
            partial.tintKind = .solid
            partial.tintColor = Self.cgColor(visible[0], alpha: 1)
            partial.tintOpacity = visible[0].alpha.clamped(to: 0 ... 1)
        default:
            partial.tintKind = .gradient
            partial.tintGradient = ThawGradient(stops: visible.map { .stop(Self.cgColor($0, alpha: $0.alpha), location: $0.location.clamped(to: 0 ... 1)) })
            partial.tintOpacity = 1
        }
        partial.hasShadow = hasShadow
        partial.hasBorder = borderWidth > 0 && (borderColor?.alpha ?? 0) > 0
        if partial.hasBorder {
            partial.borderWidth = borderWidth.clamped(to: 0.5 ... 10)
            partial.borderStyle = .solid
        }
        if let borderColor {
            partial.borderColor = Self.cgColor(borderColor, alpha: borderColor.alpha)
        }
        return partial
    }

    private static func cgColor(_ stop: Stop, alpha: Double) -> CGColor {
        CGColor(
            srgbRed: stop.red.clamped(to: 0 ... 1),
            green: stop.green.clamped(to: 0 ... 1),
            blue: stop.blue.clamped(to: 0 ... 1),
            alpha: alpha.clamped(to: 0 ... 1)
        )
    }
}
