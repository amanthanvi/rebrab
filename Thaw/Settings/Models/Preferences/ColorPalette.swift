//
//  ColorPalette.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import ThawUI

/// One saved color, kept as plain sRGB so a palette stays small and readable on disk.
/// Stored property names are persistence keys.
nonisolated struct SavedColor: Codable, Hashable, Identifiable {
    var id = UUID()
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    init(id: UUID = UUID(), red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.id = id
        self.red = red.clamped(to: 0 ... 1)
        self.green = green.clamped(to: 0 ... 1)
        self.blue = blue.clamped(to: 0 ... 1)
        self.alpha = alpha.clamped(to: 0 ... 1)
    }

    /// Reads the color in sRGB, converting from whatever space it is in. A color
    /// that can't be converted comes back nil rather than as a guess.
    init?(_ color: CGColor, id: UUID = UUID()) {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
              let components = converted.components, components.count == 4
        else { return nil }
        self.init(id: id, red: components[0], green: components[1], blue: components[2], alpha: components[3])
    }

    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// Whether the color is fully opaque, so the hex and CSS forms need no alpha.
    var isOpaque: Bool {
        alpha >= 1
    }

    /// A damaged record is read inside 0 to 1, and a missing channel as 0.
    init(from decoder: any Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self)
        func channel(_ key: CodingKeys, fallback: Double) throws -> Double {
            let value = try stored.decodeIfPresent(Double.self, forKey: key) ?? fallback
            return value.isFinite ? value.clamped(to: 0 ... 1) : fallback
        }
        try self.init(
            id: stored.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            red: channel(.red, fallback: 0),
            green: channel(.green, fallback: 0),
            blue: channel(.blue, fallback: 0),
            alpha: channel(.alpha, fallback: 1)
        )
    }
}

/// A named set of saved colors.
nonisolated struct ColorPalette: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var colors: [SavedColor] = []

    init(id: UUID = UUID(), name: String, colors: [SavedColor] = []) {
        self.id = id
        self.name = name
        self.colors = colors
    }

    /// A damaged record loses only what is damaged: a missing name reads as "Palette", and a color
    /// that cannot be read is dropped without taking the others with it.
    init(from decoder: any Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self)
        let name = try? stored.decodeIfPresent(String.self, forKey: .name)
        self.init(
            id: (try? stored.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID(),
            name: name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Palette",
            colors: ((try? stored.decodeIfPresent([Lossy<SavedColor>].self, forKey: .colors)) ?? []).compactMap(\.value)
        )
    }

    /// Reads the stored palettes, dropping any entry that is not a palette at all rather than
    /// failing the whole list, so one damaged record cannot cost the user the rest. Throws only
    /// when the data is not a list.
    static func decodeStored(_ data: Data) throws -> [ColorPalette] {
        try JSONDecoder().decode([Lossy<ColorPalette>].self, from: data).compactMap(\.value)
    }
}

/// Decodes to nil instead of throwing, for reading one element of a list.
private nonisolated struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private extension String {
    nonisolated var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

/// The ways a saved color can be copied out.
nonisolated enum ColorExportFormat: CaseIterable, Identifiable {
    case hex
    case css
    case nsColor
    case uiColor
    case swiftUI

    var id: Self {
        self
    }

    /// The menu item that copies in this format.
    var menuTitle: String {
        switch self {
        case .hex: "Copy as Hex"
        case .css: "Copy as CSS"
        case .nsColor: "Copy as NSColor"
        case .uiColor: "Copy as UIColor"
        case .swiftUI: "Copy as SwiftUI Color"
        }
    }

    /// The color written out in this format, with no trailing newline.
    func string(for color: SavedColor) -> String {
        switch self {
        case .hex:
            Self.hex(color)
        case .css:
            Self.css(color)
        case .nsColor:
            "NSColor(srgbRed: \(Self.fraction(color.red)), green: \(Self.fraction(color.green)), blue: \(Self.fraction(color.blue)), alpha: \(Self.fraction(color.alpha)))"
        case .uiColor:
            "UIColor(red: \(Self.fraction(color.red)), green: \(Self.fraction(color.green)), blue: \(Self.fraction(color.blue)), alpha: \(Self.fraction(color.alpha)))"
        case .swiftUI:
            if color.isOpaque {
                "Color(red: \(Self.fraction(color.red)), green: \(Self.fraction(color.green)), blue: \(Self.fraction(color.blue)))"
            } else {
                "Color(red: \(Self.fraction(color.red)), green: \(Self.fraction(color.green)), blue: \(Self.fraction(color.blue)), opacity: \(Self.fraction(color.alpha)))"
            }
        }
    }

    /// An uppercase #RRGGBB, or #RRGGBBAA when the color is not opaque.
    static func hex(_ color: SavedColor) -> String {
        let base = String(format: "#%02X%02X%02X", byte(color.red), byte(color.green), byte(color.blue))
        return color.isOpaque ? base : base + String(format: "%02X", byte(color.alpha))
    }

    /// rgb(r g b) in the space-separated CSS form, with / alpha when the color is not opaque.
    static func css(_ color: SavedColor) -> String {
        let channels = "\(byte(color.red)) \(byte(color.green)) \(byte(color.blue))"
        guard !color.isOpaque else { return "rgb(\(channels))" }
        return "rgb(\(channels) / \(fraction(color.alpha)))"
    }

    private static func byte(_ value: Double) -> Int {
        Int((value.clamped(to: 0 ... 1) * 255).rounded())
    }

    /// Up to three decimals, without a trailing zero, and always with a point (1.0, not 1).
    private static func fraction(_ value: Double) -> String {
        let rounded = (value.clamped(to: 0 ... 1) * 1000).rounded() / 1000
        var text = String(format: "%.3f", rounded)
        while text.hasSuffix("0"), !text.hasSuffix(".0") {
            text.removeLast()
        }
        return text
    }
}

// MARK: - Editing

nonisolated extension [ColorPalette] {
    /// The most colors one palette holds, so a palette stays a thing you can read at a glance.
    static var maximumColorsPerPalette: Int { 64 }

    /// The most palettes kept.
    static var maximumPalettes: Int { 16 }

    /// A new palette's name, numbered past any palette already named the same way.
    func nextPaletteName() -> String {
        let base = "Palette"
        let taken = Set(map(\.name))
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)") {
            number += 1
        }
        return "\(base) \(number)"
    }

    /// Adds an empty palette and returns its id, or nil when the limit is reached.
    @discardableResult
    mutating func addPalette(named name: String? = nil) -> UUID? {
        guard count < Self.maximumPalettes else { return nil }
        let palette = ColorPalette(name: name ?? nextPaletteName())
        append(palette)
        return palette.id
    }

    /// Adds a color to a palette unless it is full or already holds the same color.
    /// Returns whether the palette changed.
    @discardableResult
    mutating func add(_ color: SavedColor, toPalette paletteID: UUID) -> Bool {
        guard let index = firstIndex(where: { $0.id == paletteID }),
              self[index].colors.count < Self.maximumColorsPerPalette,
              !self[index].colors.contains(where: { $0.hasSameValue(as: color) })
        else { return false }
        self[index].colors.append(color)
        return true
    }

    mutating func remove(colorID: UUID, fromPalette paletteID: UUID) {
        guard let index = firstIndex(where: { $0.id == paletteID }) else { return }
        self[index].colors.removeAll { $0.id == colorID }
    }

    mutating func removePalette(_ paletteID: UUID) {
        removeAll { $0.id == paletteID }
    }

    /// Renames a palette. A blank name keeps the old one.
    mutating func rename(_ paletteID: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = firstIndex(where: { $0.id == paletteID }) else { return }
        self[index].name = trimmed
    }
}

private nonisolated extension SavedColor {
    /// Whether two colors are the same to the eight bits each channel is written with.
    func hasSameValue(as other: SavedColor) -> Bool {
        ColorExportFormat.hex(self) == ColorExportFormat.hex(other)
    }
}
