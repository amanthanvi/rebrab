//
//  ColorSwatchImageTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// A saved color's swatch is an image, which a borderless menu draws; the SwiftUI shape it replaces drew nothing.
@MainActor
@Suite("Color swatch image")
struct ColorSwatchImageTests {
    private func centerColor(of image: NSImage) throws -> NSColor {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 28, pixelsHigh: 28, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 28, height: 28))
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.colorAt(x: 14, y: 14)?.usingColorSpace(.sRGB))
    }

    @Test("The swatch is drawn in the saved color, at the swatch's size, and keeps its color in menus")
    func drawsTheColor() throws {
        let image = ColorSwatchImage.make(SavedColor(red: 1, green: 0.75, blue: 0))
        #expect(image.size == NSSize(width: 28, height: 28))
        #expect(!image.isTemplate)
        let center = try centerColor(of: image)
        #expect(abs(center.redComponent - 1) < 0.05)
        #expect(abs(center.greenComponent - 0.75) < 0.05)
        #expect(center.blueComponent < 0.05)
        #expect(center.alphaComponent > 0.95)
    }

    /// STY-019: the colors a palette saves come back from Defaults as they went in, a color from another space as its
    /// sRGB reading, and each reloaded swatch draws its color (the row the sweep saw blank).
    @Test("A saved color comes back from the stored palettes the same, and its reloaded swatch draws it", .scratchDefaults)
    func savedAndReloaded() throws {
        let displayP3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let p3Teal = try #require(CGColor(colorSpace: displayP3, components: [0.2, 0.6, 0.55, 1]))
        let teal = try #require(SavedColor(p3Teal))
        let amber = SavedColor(red: 1, green: 0.75, blue: 0)
        let saving = AppearanceSettings()
        saving.colorPalettes = [ColorPalette(name: "Brand", colors: [amber, teal])]
        let loading = AppearanceSettings()
        loading.loadInitialState()
        let colors = try #require(loading.colorPalettes.first?.colors)
        #expect(colors == [amber, teal], "the same colors, ids included, in their order")
        for color in colors {
            let center = try centerColor(of: ColorSwatchImage.make(color))
            #expect(abs(center.redComponent - color.red) < 0.06, "\(color)")
            #expect(abs(center.greenComponent - color.green) < 0.06, "\(color)")
            #expect(abs(center.blueComponent - color.blue) < 0.06, "\(color)")
            #expect(center.alphaComponent > 0.95, "\(color)")
        }
    }
}
