//
//  MenuBarAppearanceConfigurationV2.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Shape and margins apply to every appearance; partial configurations supply static or dynamic light/dark colors, tints, and backgrounds.
/// Stored property names are persistence keys.
nonisolated struct MenuBarAppearanceConfigurationV2: Hashable {
    var lightModeConfiguration: MenuBarAppearancePartialConfiguration
    var darkModeConfiguration: MenuBarAppearancePartialConfiguration
    var staticConfiguration: MenuBarAppearancePartialConfiguration
    var shapeKind: MenuBarShapeKind
    var fullShapeInfo: MenuBarFullShapeInfo
    var splitShapeInfo: MenuBarSplitShapeInfo
    var notchShapeInfo: MenuBarNotchShapeInfo
    var isInset: Bool
    var leftMargin: Double
    var rightMargin: Double
    var notchMargin: Double
    var isDynamic: Bool
    /// The Thaw Bar's own appearance, when it does not match the menu bar's.
    var thawBarAppearance: ThawBarAppearance
    /// With the split shape, whether the icons get one pill for each run of items between spacers
    /// rather than one pill around them all.
    var separatesPills = false
    var separatesGroups = false

    /// Only the selected shape's info determines rounding; other shape settings are ignored.
    var hasRoundedShape: Bool {
        switch shapeKind {
        case .noShape: false
        case .full: fullShapeInfo.hasRoundedShape
        case .split: splitShapeInfo.hasRoundedShape
        case .notch: notchShapeInfo.hasRoundedShape
        }
    }

    /// Dynamic colors track system appearance; otherwise use staticConfiguration.
    @MainActor
    var current: MenuBarAppearancePartialConfiguration {
        guard isDynamic else {
            return staticConfiguration
        }
        return switch SystemAppearance.current {
        case .light: lightModeConfiguration
        case .dark: darkModeConfiguration
        }
    }

    /// Resolves the entire floating bar appearance from its selected owner.
    @MainActor
    var resolvedThawBarAppearance: ResolvedThawBarAppearance {
        if thawBarAppearance.overridesMenuBar {
            return ResolvedThawBarAppearance(
                cornerRoundness: thawBarAppearance.cornerRoundness,
                fillConfiguration: thawBarAppearance.fillConfiguration
            )
        }
        return ResolvedThawBarAppearance(cornerRoundness: shapeRoundness, fillConfiguration: menuBarFill())
    }
}

// MARK: Default Configuration

nonisolated extension MenuBarAppearanceConfigurationV2 {
    static let defaultConfiguration = MenuBarAppearanceConfigurationV2(
        lightModeConfiguration: .defaultConfiguration,
        darkModeConfiguration: .defaultConfiguration,
        staticConfiguration: .defaultConfiguration,
        shapeKind: .noShape,
        fullShapeInfo: .defaultValue,
        splitShapeInfo: .defaultValue,
        notchShapeInfo: .defaultValue,
        isInset: true,
        leftMargin: 0,
        rightMargin: 0,
        notchMargin: 0,
        isDynamic: false,
        thawBarAppearance: .defaultConfiguration
    )
}

nonisolated extension MenuBarAppearanceConfigurationV2: Codable {
    /// Case names are on-disk keys; renaming them strands stored values.
    private enum CodingKeys: CodingKey {
        case lightModeConfiguration
        case darkModeConfiguration
        case staticConfiguration
        case shapeKind
        case fullShapeInfo
        case splitShapeInfo
        case notchShapeInfo
        case isInset
        case leftMargin
        case rightMargin
        case notchMargin
        case isDynamic
        case thawBarAppearance
        case separatesPills
        case separatesGroups
    }

    init(from decoder: any Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self)

        // Every key is optional on read: settings written before a property
        // existed simply take that property's default.
        let fallback = Self.defaultConfiguration

        try self.init(
            lightModeConfiguration: stored.value(forKey: .lightModeConfiguration, or: fallback.lightModeConfiguration),
            darkModeConfiguration: stored.value(forKey: .darkModeConfiguration, or: fallback.darkModeConfiguration),
            staticConfiguration: stored.value(forKey: .staticConfiguration, or: fallback.staticConfiguration),
            shapeKind: stored.value(forKey: .shapeKind, or: fallback.shapeKind),
            fullShapeInfo: stored.value(forKey: .fullShapeInfo, or: fallback.fullShapeInfo),
            splitShapeInfo: stored.value(forKey: .splitShapeInfo, or: fallback.splitShapeInfo),
            notchShapeInfo: stored.value(forKey: .notchShapeInfo, or: fallback.notchShapeInfo),
            isInset: stored.value(forKey: .isInset, or: fallback.isInset),
            leftMargin: stored.value(forKey: .leftMargin, or: fallback.leftMargin),
            rightMargin: stored.value(forKey: .rightMargin, or: fallback.rightMargin),
            notchMargin: stored.value(forKey: .notchMargin, or: fallback.notchMargin),
            isDynamic: stored.value(forKey: .isDynamic, or: fallback.isDynamic),
            thawBarAppearance: stored.decodeIfPresent(ThawBarAppearance.self, forKey: .thawBarAppearance) ?? fallback.thawBarAppearance,
            separatesPills: stored.value(forKey: .separatesPills, or: fallback.separatesPills),
            separatesGroups: stored.value(forKey: .separatesGroups, or: fallback.separatesGroups)
        )
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(lightModeConfiguration, forKey: .lightModeConfiguration)
        try values.encode(darkModeConfiguration, forKey: .darkModeConfiguration)
        try values.encode(staticConfiguration, forKey: .staticConfiguration)
        try values.encode(shapeKind, forKey: .shapeKind)
        try values.encode(fullShapeInfo, forKey: .fullShapeInfo)
        try values.encode(splitShapeInfo, forKey: .splitShapeInfo)
        try values.encode(notchShapeInfo, forKey: .notchShapeInfo)
        try values.encode(isInset, forKey: .isInset)
        try values.encode(leftMargin, forKey: .leftMargin)
        try values.encode(rightMargin, forKey: .rightMargin)
        try values.encode(notchMargin, forKey: .notchMargin)
        try values.encode(isDynamic, forKey: .isDynamic)
        try values.encode(thawBarAppearance, forKey: .thawBarAppearance)
        try values.encode(separatesPills, forKey: .separatesPills)
        try values.encode(separatesGroups, forKey: .separatesGroups)
    }
}

// MARK: - MenuBarAppearancePartialConfiguration

/// Per-mode tint, background, border, and shadow settings.
/// Stored property names are persistence keys.
nonisolated struct MenuBarAppearancePartialConfiguration: Hashable {
    var hasShadow: Bool
    var hasBorder: Bool
    var borderColor: CGColor
    var borderWidth: Double
    var tintKind: MenuBarTintKind
    var tintColor: CGColor
    var tintGradient: ThawGradient
    var tintOpacity: Double
    var backgroundKind: MenuBarBackgroundKind
    var backgroundColor: CGColor
    var backgroundGradient: ThawGradient
    var backgroundOpacity: Double
    var backgroundHasShadow: Bool
    var backgroundHasBorder: Bool
    var backgroundBorderColor: CGColor
    var backgroundBorderWidth: Double
    var backgroundGlassStyle: MenuBarGlassStyle
    var tintGlassStyle: MenuBarGlassStyle
    var backgroundGlassIsColored: Bool
    var tintGlassIsColored: Bool
    /// MenuBarAppearanceManager syncs the accent into backgroundColor so renderers and older builds see a plain color.
    var backgroundUsesAccentColor = false
    /// Whether tintColor follows the system accent color, as above.
    var tintUsesAccentColor = false
    /// Whether plain background glass takes a tint; see MenuBarGlassFinish.
    var backgroundGlassIsTinted = false
    /// Whether plain shape-fill glass takes a tint.
    var tintGlassIsTinted = false
    var borderStyle: MenuBarBorderStyle = .solid
    /// How thick the background's Material blur is.
    var backgroundMaterialThickness = MenuBarMaterialThickness.default
    /// How thick the shape fill's Material blur is.
    var tintMaterialThickness = MenuBarMaterialThickness.default

    /// Absent until the user chooses an appearance, preserving each finish's historical default.
    var backgroundMode: MenuBarSurfaceMode?
    var tintMode: MenuBarSurfaceMode?

    var backgroundGlassFinish: MenuBarGlassFinish {
        get { MenuBarGlassFinish(style: backgroundGlassStyle, isTinted: backgroundGlassIsTinted) }
        set { (backgroundGlassStyle, backgroundGlassIsTinted) = (newValue.style, newValue.isTinted) }
    }

    var tintGlassFinish: MenuBarGlassFinish {
        get { MenuBarGlassFinish(style: tintGlassStyle, isTinted: tintGlassIsTinted) }
        set { (tintGlassStyle, tintGlassIsTinted) = (newValue.style, newValue.isTinted) }
    }
}

// MARK: Default Partial Configuration

nonisolated extension MenuBarAppearancePartialConfiguration {
    static let defaultConfiguration = MenuBarAppearancePartialConfiguration(
        hasShadow: true,
        hasBorder: true,
        borderColor: .black,
        borderWidth: 1,
        tintKind: .solid,
        tintColor: .black,
        tintGradient: .defaultMenuBarTint,
        tintOpacity: 0.2,
        backgroundKind: .appDefault,
        backgroundColor: .black,
        backgroundGradient: .defaultMenuBarTint,
        backgroundOpacity: 0.2,
        backgroundHasShadow: false,
        backgroundHasBorder: false,
        backgroundBorderColor: .black,
        backgroundBorderWidth: 1,
        backgroundGlassStyle: .regular,
        tintGlassStyle: .regular,
        backgroundGlassIsColored: false,
        tintGlassIsColored: false
    )
}

// MARK: - ResolvedThawBarAppearance

/// Resolves inheritance once so the renderer uses one consistent appearance.
@dynamicMemberLookup
nonisolated struct ResolvedThawBarAppearance: Hashable {
    var cornerRoundness: Double
    var fillConfiguration: MenuBarAppearancePartialConfiguration

    /// Reads a fill value, such as tintKind, straight off the resolved look.
    subscript<Value>(dynamicMember keyPath: KeyPath<MenuBarAppearancePartialConfiguration, Value>) -> Value {
        fillConfiguration[keyPath: keyPath]
    }
}

// MARK: - ThawBarAppearance

/// An optional, independently stored appearance for the floating bar: MenuBarAppearancePartialConfiguration's
/// fill values, stored flat beside the two the bar adds.
@dynamicMemberLookup
nonisolated struct ThawBarAppearance: Hashable {
    var overridesMenuBar: Bool
    var cornerRoundness: Double
    private var fill: MenuBarAppearancePartialConfiguration

    /// The bar's tint, background, border and shadow. The Thaw Bar draws solid borders only,
    /// so whatever border style comes in is set back to solid.
    var fillConfiguration: MenuBarAppearancePartialConfiguration {
        get { fill }
        set { fill = Self.solidBordered(newValue) }
    }

    init(overridesMenuBar: Bool, cornerRoundness: Double, fillConfiguration: MenuBarAppearancePartialConfiguration) {
        self.overridesMenuBar = overridesMenuBar
        self.cornerRoundness = cornerRoundness
        self.fill = Self.solidBordered(fillConfiguration)
    }

    /// Reads and writes a fill value, such as tintKind, straight on the look.
    subscript<Value>(dynamicMember keyPath: WritableKeyPath<MenuBarAppearancePartialConfiguration, Value>) -> Value {
        get { fill[keyPath: keyPath] }
        set {
            var updated = fill
            updated[keyPath: keyPath] = newValue
            fillConfiguration = updated
        }
    }

    private static func solidBordered(_ configuration: MenuBarAppearancePartialConfiguration) -> MenuBarAppearancePartialConfiguration {
        var configuration = configuration
        configuration.borderStyle = .solid
        return configuration
    }
}

nonisolated extension MenuBarAppearanceConfigurationV2 {
    /// This configuration with every accent-following color, in every mode
    /// and in the Thaw Bar's own look, set to accent.
    func withAccentColor(_ accent: CGColor) -> Self {
        var copy = self
        copy.staticConfiguration = copy.staticConfiguration.withAccentColor(accent)
        copy.lightModeConfiguration = copy.lightModeConfiguration.withAccentColor(accent)
        copy.darkModeConfiguration = copy.darkModeConfiguration.withAccentColor(accent)
        copy.thawBarAppearance.fillConfiguration = copy.thawBarAppearance.fillConfiguration.withAccentColor(accent)
        return copy
    }
}

nonisolated extension ThawBarAppearance {
    static let defaultConfiguration = ThawBarAppearance(overridesMenuBar: false, cornerRoundness: 0, fillConfiguration: .defaultConfiguration)

    init(seededFrom resolved: ResolvedThawBarAppearance) {
        self.init(overridesMenuBar: true, cornerRoundness: resolved.cornerRoundness, fillConfiguration: resolved.fillConfiguration)
    }
}

nonisolated extension ThawBarAppearance: Codable {
    private enum CodingKeys: CodingKey {
        case overridesMenuBar
    }

    /// The stored look is one flat dictionary: overridesMenuBar, the corner keys ThawBarCornerRoundness owns,
    /// and the fill keys, which MenuBarAppearancePartialConfiguration reads with its own fallbacks.
    init(from decoder: any Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            overridesMenuBar: stored.decodeIfPresent(Bool.self, forKey: .overridesMenuBar) ?? Self.defaultConfiguration.overridesMenuBar,
            cornerRoundness: ThawBarCornerRoundness.decode(from: decoder),
            fillConfiguration: MenuBarAppearancePartialConfiguration(from: decoder)
        )
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(overridesMenuBar, forKey: .overridesMenuBar)
        try ThawBarCornerRoundness.encode(cornerRoundness, to: encoder)
        try fill.encode(to: encoder, includesBorderStyle: false)
    }
}

extension MenuBarAppearanceConfigurationV2 {
    /// Match the menu bar until the first independent edit. Switching back and forth keeps the saved Bar look.
    @MainActor
    mutating func setOwnBarLook(_ enabled: Bool) {
        if enabled, thawBarAppearance == .defaultConfiguration {
            thawBarAppearance = ThawBarAppearance(seededFrom: resolvedThawBarAppearance)
        } else {
            thawBarAppearance.overridesMenuBar = enabled
        }
    }

    /// Reset Appearance affects only the menu bar. The secondary bar has its own page.
    nonisolated func resettingMenuBar() -> Self {
        var reset = Self.defaultConfiguration
        reset.thawBarAppearance = thawBarAppearance
        return reset
    }
}
