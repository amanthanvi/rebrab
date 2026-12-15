//
//  MenuBarAppearancePartialConfiguration+Coding.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

// MARK: MenuBarAppearancePartialConfiguration: Codable

nonisolated extension MenuBarAppearancePartialConfiguration: Codable {
    /// The names under which the values are stored. As there, the case names are
    /// the on-disk format and cannot be renamed, as in MenuBarAppearanceConfigurationV2.
    private enum CodingKeys: CodingKey {
        case hasShadow
        case hasBorder
        case borderColor
        case borderWidth
        case tintKind
        case tintColor
        case tintGradient
        case tintOpacity
        case backgroundKind
        case backgroundColor
        case backgroundGradient
        case backgroundOpacity
        case backgroundHasShadow
        case backgroundHasBorder
        case backgroundBorderColor
        case backgroundBorderWidth
        case backgroundGlassStyle
        case tintGlassStyle
        case backgroundGlassIsColored
        case tintGlassIsColored
        case backgroundUsesAccentColor
        case tintUsesAccentColor
        case backgroundGlassIsTinted
        case tintGlassIsTinted
        /// Only read, with the next key, to move Match System, which older builds wrote, to plain glass.
        case backgroundGlassFollowsSystem
        case tintGlassFollowsSystem
        case borderStyle
        case backgroundMaterialThickness
        case tintMaterialThickness
    }

    init(from decoder: any Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Self.defaultConfiguration
        let (backgroundGlass, tintGlass) = try MenuBarGlassFinish.decodeSurfaces(from: stored, fallback: fallback)

        try self.init(
            hasShadow: stored.value(forKey: .hasShadow, or: fallback.hasShadow),
            hasBorder: stored.value(forKey: .hasBorder, or: fallback.hasBorder),
            borderColor: stored.color(forKey: .borderColor, or: fallback.borderColor),
            borderWidth: stored.value(forKey: .borderWidth, or: fallback.borderWidth),
            tintKind: stored.value(forKey: .tintKind, or: fallback.tintKind),
            tintColor: stored.color(forKey: .tintColor, or: fallback.tintColor),
            tintGradient: stored.value(forKey: .tintGradient, or: fallback.tintGradient),
            tintOpacity: stored.value(forKey: .tintOpacity, or: fallback.tintOpacity),
            backgroundKind: stored.value(forKey: .backgroundKind, or: fallback.backgroundKind),
            backgroundColor: stored.color(forKey: .backgroundColor, or: fallback.backgroundColor),
            backgroundGradient: stored.value(forKey: .backgroundGradient, or: fallback.backgroundGradient),
            backgroundOpacity: stored.value(forKey: .backgroundOpacity, or: fallback.backgroundOpacity),
            backgroundHasShadow: stored.value(forKey: .backgroundHasShadow, or: fallback.backgroundHasShadow),
            backgroundHasBorder: stored.value(forKey: .backgroundHasBorder, or: fallback.backgroundHasBorder),
            backgroundBorderColor: stored.color(forKey: .backgroundBorderColor, or: fallback.backgroundBorderColor),
            backgroundBorderWidth: stored.value(forKey: .backgroundBorderWidth, or: fallback.backgroundBorderWidth),
            backgroundGlassStyle: backgroundGlass.style,
            tintGlassStyle: tintGlass.style,
            backgroundGlassIsColored: stored.value(forKey: .backgroundGlassIsColored, or: fallback.backgroundGlassIsColored),
            tintGlassIsColored: stored.value(forKey: .tintGlassIsColored, or: fallback.tintGlassIsColored),
            backgroundUsesAccentColor: stored.value(forKey: .backgroundUsesAccentColor, or: fallback.backgroundUsesAccentColor),
            tintUsesAccentColor: stored.value(forKey: .tintUsesAccentColor, or: fallback.tintUsesAccentColor),
            backgroundGlassIsTinted: backgroundGlass.isTinted,
            tintGlassIsTinted: tintGlass.isTinted,
            borderStyle: stored.value(forKey: .borderStyle, or: fallback.borderStyle),
            backgroundMaterialThickness: stored.value(forKey: .backgroundMaterialThickness, or: fallback.backgroundMaterialThickness),
            tintMaterialThickness: stored.value(forKey: .tintMaterialThickness, or: fallback.tintMaterialThickness)
        )
    }

    func encode(to encoder: any Encoder) throws {
        try encode(to: encoder, includesBorderStyle: true)
    }

    /// Writes every value beside whatever else the encoder holds. The Thaw Bar's own look has no border style
    /// and has never stored one, so it leaves that key out.
    func encode(to encoder: any Encoder, includesBorderStyle: Bool) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(hasShadow, forKey: .hasShadow)
        try values.encode(hasBorder, forKey: .hasBorder)
        try values.encode(borderColor, forKey: .borderColor)
        try values.encode(borderWidth, forKey: .borderWidth)
        try values.encode(tintKind, forKey: .tintKind)
        try values.encode(tintColor, forKey: .tintColor)
        try values.encode(tintGradient, forKey: .tintGradient)
        try values.encode(tintOpacity, forKey: .tintOpacity)
        try values.encode(backgroundKind, forKey: .backgroundKind)
        try values.encode(backgroundColor, forKey: .backgroundColor)
        try values.encode(backgroundGradient, forKey: .backgroundGradient)
        try values.encode(backgroundOpacity, forKey: .backgroundOpacity)
        try values.encode(backgroundHasShadow, forKey: .backgroundHasShadow)
        try values.encode(backgroundHasBorder, forKey: .backgroundHasBorder)
        try values.encode(backgroundBorderColor, forKey: .backgroundBorderColor)
        try values.encode(backgroundBorderWidth, forKey: .backgroundBorderWidth)
        try values.encode(backgroundGlassStyle, forKey: .backgroundGlassStyle)
        try values.encode(tintGlassStyle, forKey: .tintGlassStyle)
        try values.encode(backgroundGlassIsColored, forKey: .backgroundGlassIsColored)
        try values.encode(tintGlassIsColored, forKey: .tintGlassIsColored)
        try values.encode(backgroundUsesAccentColor, forKey: .backgroundUsesAccentColor)
        try values.encode(tintUsesAccentColor, forKey: .tintUsesAccentColor)
        try values.encode(backgroundGlassIsTinted, forKey: .backgroundGlassIsTinted)
        try values.encode(tintGlassIsTinted, forKey: .tintGlassIsTinted)
        try values.encode(backgroundMaterialThickness, forKey: .backgroundMaterialThickness)
        try values.encode(tintMaterialThickness, forKey: .tintMaterialThickness)
        if includesBorderStyle {
            try values.encode(borderStyle, forKey: .borderStyle)
        }
    }

    /// This configuration with every accent-following color set to accent.
    func withAccentColor(_ accent: CGColor) -> Self {
        var copy = self
        if copy.backgroundUsesAccentColor {
            copy.backgroundColor = accent
        }
        if copy.tintUsesAccentColor {
            copy.tintColor = accent
        }
        return copy
    }
}

// MARK: Coding Helpers

nonisolated extension KeyedDecodingContainer {
    /// Decodes the value for key, substituting fallback when the key is
    /// absent or explicitly null.
    func value<Value: Decodable>(forKey key: Key, or fallback: Value) throws -> Value {
        try decodeIfPresent(Value.self, forKey: key) ?? fallback
    }

    /// Decodes a color stored in ThawColor's representation.
    func color(forKey key: Key, or fallback: CGColor) throws -> CGColor {
        try decodeIfPresent(ThawColor.self, forKey: key)?.cgColor ?? fallback
    }
}

nonisolated extension KeyedEncodingContainer {
    /// Encodes a color in ThawColor's representation, matching color(forKey:or:).
    mutating func encode(_ color: CGColor, forKey key: Key) throws {
        try encode(ThawColor(cgColor: color), forKey: key)
    }
}
