//
//  ColorPaletteTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import Testing
@testable import Thaw

@Suite("Saved color palettes")
struct ColorPaletteTests {
    private let orange = SavedColor(red: 1, green: 0.5, blue: 0)

    // MARK: Export formats

    @Test("Hex is uppercase #RRGGBB, with the alpha byte only when the color is not opaque")
    func hex() {
        #expect(ColorExportFormat.hex.string(for: orange) == "#FF8000")
        #expect(ColorExportFormat.hex.string(for: SavedColor(red: 0, green: 0, blue: 0)) == "#000000")
        #expect(ColorExportFormat.hex.string(for: SavedColor(red: 1, green: 0.5, blue: 0, alpha: 0.5)) == "#FF800080")
    }

    @Test("CSS writes space-separated rgb(), with / alpha when not opaque")
    func css() {
        #expect(ColorExportFormat.css.string(for: orange) == "rgb(255 128 0)")
        #expect(ColorExportFormat.css.string(for: SavedColor(red: 1, green: 0.5, blue: 0, alpha: 0.25)) == "rgb(255 128 0 / 0.25)")
    }

    @Test("NSColor and UIColor write sRGB initializers with trimmed decimals")
    func appKitAndUIKit() {
        #expect(ColorExportFormat.nsColor.string(for: orange) == "NSColor(srgbRed: 1.0, green: 0.5, blue: 0.0, alpha: 1.0)")
        #expect(ColorExportFormat.uiColor.string(for: orange) == "UIColor(red: 1.0, green: 0.5, blue: 0.0, alpha: 1.0)")
    }

    @Test("SwiftUI names the opacity only when the color is not opaque")
    func swiftUI() {
        #expect(ColorExportFormat.swiftUI.string(for: orange) == "Color(red: 1.0, green: 0.5, blue: 0.0)")
        let translucent = SavedColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.75)
        #expect(ColorExportFormat.swiftUI.string(for: translucent) == "Color(red: 0.2, green: 0.4, blue: 0.6, opacity: 0.75)")
    }

    @Test("Decimals are rounded to three places")
    func decimalsRound() {
        let color = SavedColor(red: 1.0 / 3.0, green: 2.0 / 3.0, blue: 0.12345)
        #expect(ColorExportFormat.uiColor.string(for: color) == "UIColor(red: 0.333, green: 0.667, blue: 0.123, alpha: 1.0)")
    }

    @Test("Every format has its own menu title")
    func menuTitles() {
        let titles = ColorExportFormat.allCases.map(\.menuTitle)
        #expect(Set(titles).count == ColorExportFormat.allCases.count)
        #expect(titles.contains("Copy as SwiftUI Color"))
    }

    // MARK: Conversion

    @Test("A color in another space is read in sRGB")
    func readsInSRGB() throws {
        let displayP3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let p3White = try #require(CGColor(colorSpace: displayP3, components: [1, 1, 1, 1]))
        let saved = try #require(SavedColor(p3White))
        #expect(ColorExportFormat.hex.string(for: saved) == "#FFFFFF")

        let p3Red = try #require(CGColor(colorSpace: displayP3, components: [1, 0, 0, 1]))
        let red = try #require(SavedColor(p3Red))
        // Display P3 red is outside sRGB; the conversion keeps it in range rather than wrapping.
        #expect(red.red == 1 && red.green >= 0 && red.blue >= 0)
    }

    @Test("A gray color is read with its channels spread out")
    func readsGray() throws {
        let white = try #require(SavedColor(CGColor(gray: 1, alpha: 1)))
        let black = try #require(SavedColor(CGColor(gray: 0, alpha: 0.5)))
        #expect(ColorExportFormat.hex.string(for: white) == "#FFFFFF")
        #expect(ColorExportFormat.hex.string(for: black) == "#00000080")
        let middle = try #require(SavedColor(CGColor(gray: 0.5, alpha: 1)))
        #expect(abs(middle.red - middle.green) < 0.001 && abs(middle.green - middle.blue) < 0.001)
    }

    @Test("Channels are held inside 0 to 1")
    func channelsClamp() {
        let color = SavedColor(red: 2, green: -1, blue: 0.5, alpha: 3)
        #expect(color.red == 1 && color.green == 0 && color.blue == 0.5 && color.alpha == 1)
    }

    // MARK: Storage

    @Test("A palette survives a round trip through JSON")
    func roundTrip() throws {
        let palette = ColorPalette(name: "Brand", colors: [orange, SavedColor(red: 0, green: 1, blue: 1, alpha: 0.5)])
        let decoded = try JSONDecoder().decode([ColorPalette].self, from: JSONEncoder().encode([palette]))
        #expect(decoded == [palette])
    }

    @Test("A damaged color reads inside range, a missing channel as zero and a missing alpha as opaque")
    func damagedColorsRead() throws {
        let json = Data(#"{"red": 7, "blue": -3}"#.utf8)
        let color = try JSONDecoder().decode(SavedColor.self, from: json)
        #expect(color.red == 1 && color.green == 0 && color.blue == 0 && color.alpha == 1)
    }

    @Test("A damaged palette or color costs only itself, not the other palettes")
    func damagedEntriesDoNotLoseTheRest() throws {
        let json = Data("""
        [
          {"name": "Good", "colors": [{"red": 1, "green": 0, "blue": 0}]},
          "not a palette",
          {"name": 5, "colors": [{"red": 0, "green": 1, "blue": 0}, "bad color", 7]},
          {"colors": "nope"},
          {"name": "Last", "colors": []}
        ]
        """.utf8)
        let palettes = try ColorPalette.decodeStored(json)
        #expect(palettes.map(\.name) == ["Good", "Palette", "Palette", "Last"])
        #expect(palettes[0].colors.count == 1)
        // The unreadable name falls back, and the readable color survives beside two unreadable ones.
        #expect(palettes[1].colors.count == 1)
        #expect(palettes[2].colors.isEmpty)
    }

    @Test("Stored data that is not a list is still an error")
    func notAListThrows() {
        #expect(throws: (any Error).self) {
            try ColorPalette.decodeStored(Data(#"{"name": "x"}"#.utf8))
        }
    }

    // MARK: Editing

    @Test("New palettes are numbered past the names already taken")
    func paletteNames() {
        var palettes = [ColorPalette]()
        palettes.addPalette()
        palettes.addPalette()
        palettes.addPalette(named: "Brand")
        palettes.addPalette()
        #expect(palettes.map(\.name) == ["Palette", "Palette 2", "Brand", "Palette 3"])
    }

    @Test("A palette keeps each color once, up to its limit")
    func colorsAreUniqueAndBounded() throws {
        var palettes = [ColorPalette]()
        let created = palettes.addPalette()
        let id = try #require(created)
        let firstAdded = palettes.add(orange, toPalette: id)
        let duplicateAdded = palettes.add(SavedColor(red: 1, green: 0.5, blue: 0), toPalette: id)
        #expect(firstAdded)
        #expect(!duplicateAdded)
        #expect(palettes[0].colors.count == 1)

        for index in 0 ..< ([ColorPalette].maximumColorsPerPalette + 5) {
            palettes.add(SavedColor(red: Double(index) / 100, green: 0, blue: 1), toPalette: id)
        }
        #expect(palettes[0].colors.count == [ColorPalette].maximumColorsPerPalette)
    }

    @Test("The number of palettes is bounded")
    func palettesAreBounded() {
        var palettes = [ColorPalette]()
        for _ in 0 ..< ([ColorPalette].maximumPalettes + 3) {
            palettes.addPalette()
        }
        let extra = palettes.addPalette()
        #expect(palettes.count == [ColorPalette].maximumPalettes)
        #expect(extra == nil)
    }

    @Test("Colors and palettes remove by id, and a blank name keeps the old one")
    func removalAndRename() throws {
        var palettes = [ColorPalette]()
        let created = palettes.addPalette(named: "A")
        let id = try #require(created)
        palettes.add(orange, toPalette: id)
        palettes.remove(colorID: orange.id, fromPalette: id)
        #expect(palettes[0].colors.isEmpty)

        palettes.rename(id, to: "   ")
        #expect(palettes[0].name == "A")
        palettes.rename(id, to: "  Brand ")
        #expect(palettes[0].name == "Brand")

        palettes.removePalette(id)
        #expect(palettes.isEmpty)
    }
}
