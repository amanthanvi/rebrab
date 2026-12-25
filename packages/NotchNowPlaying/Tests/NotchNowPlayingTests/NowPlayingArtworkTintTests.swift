//
//  NowPlayingArtworkTintTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import ImageIO
@testable import NotchNowPlaying
import Testing

/// The artwork's average is the mean of its own pixel values, whatever its colour space, depth, alpha and shape. What's
/// expected is worked out from the values each picture is made of, to within one level in 255.
@Suite("The artwork's average colour")
struct NowPlayingArtworkTintTests {
    /// A picture's layout: how its pixels are stored, and the colour space they're labelled with.
    struct Layout: CustomTestStringConvertible, Sendable {
        var testDescription: String
        var space: CGColorSpace
        var alpha = CGImageAlphaInfo.noneSkipLast
        var bits = 8
        var isFloat = false
        var width = 48
        var height = 32

        var isGrey: Bool { space.model == .monochrome }
    }

    private static func named(_ name: CFString) -> CGColorSpace {
        CGColorSpace(name: name) ?? CGColorSpaceCreateDeviceRGB()
    }

    static let layouts: [Layout] = [
        Layout(testDescription: "sRGB", space: named(CGColorSpace.sRGB)),
        Layout(testDescription: "Display P3", space: named(CGColorSpace.displayP3)),
        Layout(testDescription: "Adobe RGB", space: named(CGColorSpace.adobeRGB1998)),
        Layout(testDescription: "linear RGB", space: named(CGColorSpace.genericRGBLinear)),
        Layout(testDescription: "BT.2100 PQ", space: named(CGColorSpace.itur_2100_PQ)),
        // No 8-bit bitmap can be made in these two.
        Layout(testDescription: "extended sRGB", space: named(CGColorSpace.extendedSRGB)),
        Layout(testDescription: "extended linear sRGB, half float", space: named(CGColorSpace.extendedLinearSRGB), bits: 16, isFloat: true),
        Layout(testDescription: "16-bit sRGB", space: named(CGColorSpace.sRGB), bits: 16),
        Layout(testDescription: "16-bit Display P3", space: named(CGColorSpace.displayP3), bits: 16),
        Layout(testDescription: "grey", space: CGColorSpaceCreateDeviceGray(), alpha: .none),
        Layout(testDescription: "linear grey", space: named(CGColorSpace.linearGray), alpha: .none),
        Layout(testDescription: "16-bit grey", space: named(CGColorSpace.genericGrayGamma2_2), alpha: .none, bits: 16),
        Layout(testDescription: "grey with alpha", space: named(CGColorSpace.genericGrayGamma2_2), alpha: .last),
        Layout(testDescription: "premultiplied alpha", space: named(CGColorSpace.sRGB), alpha: .premultipliedLast),
        Layout(testDescription: "premultiplied alpha first", space: named(CGColorSpace.sRGB), alpha: .premultipliedFirst),
        Layout(testDescription: "straight alpha", space: named(CGColorSpace.sRGB), alpha: .last),
        Layout(testDescription: "straight alpha first, Display P3", space: named(CGColorSpace.displayP3), alpha: .first),
        Layout(testDescription: "16-bit straight alpha", space: named(CGColorSpace.sRGB), alpha: .last, bits: 16),
        Layout(testDescription: "one pixel", space: named(CGColorSpace.sRGB), width: 1, height: 1),
        Layout(testDescription: "one row", space: named(CGColorSpace.sRGB), width: 192, height: 1),
        Layout(testDescription: "one column", space: named(CGColorSpace.sRGB), width: 1, height: 192),
        Layout(testDescription: "very wide", space: named(CGColorSpace.displayP3), width: 4096, height: 3),
    ]

    /// A colour channel's value at a pixel, 0 to 1: three ramps that differ, so a swapped channel or a lost row shows.
    static func value(_ x: Int, _ y: Int, _ channel: Int, in layout: Layout) -> Double {
        let across = Double(x) / Double(layout.width), down = Double(y) / Double(layout.height)
        return [0.3 + 0.6 * across, 0.75 - 0.6 * down, 0.1 + 0.2 * across * down][channel]
    }

    static func opacity(_ x: Int, _ y: Int) -> Double {
        Double((x * 7 + y * 13) % 256) / 255
    }

    /// The picture, written pixel by pixel, so it needs no bitmap context for its space.
    static func picture(_ layout: Layout, opacity: (Int, Int) -> Double = opacity) throws -> CGImage {
        let colours = layout.isGrey ? 1 : 3
        let isPremultiplied = [.premultipliedFirst, .premultipliedLast].contains(layout.alpha)
        let isAlphaFirst = [.premultipliedFirst, .first].contains(layout.alpha)
        var data = Data()
        for y in 0 ..< layout.height {
            for x in 0 ..< layout.width {
                let alpha = layout.alpha == .noneSkipLast ? 1 : opacity(x, y)
                var pixel = (0 ..< colours).map { value(x, y, $0, in: layout) * (isPremultiplied ? alpha : 1) }
                if layout.alpha != .none { pixel.insert(alpha, at: isAlphaFirst ? 0 : colours) }
                for component in pixel {
                    if layout.isFloat {
                        withUnsafeBytes(of: Float16(component).bitPattern.bigEndian) { data.append(contentsOf: $0) }
                    } else if layout.bits == 16 {
                        withUnsafeBytes(of: UInt16((component * 65535).rounded()).bigEndian) { data.append(contentsOf: $0) }
                    } else {
                        data.append(UInt8((component * 255).rounded()))
                    }
                }
            }
        }
        var info = CGBitmapInfo(rawValue: layout.alpha.rawValue)
        if layout.isFloat { info.insert(.floatComponents) }
        let bitsPerPixel = (colours + (layout.alpha == .none ? 0 : 1)) * layout.bits
        let provider = try #require(CGDataProvider(data: data as CFData))
        return try #require(CGImage(
            width: layout.width, height: layout.height, bitsPerComponent: layout.bits, bitsPerPixel: bitsPerPixel,
            bytesPerRow: layout.width * bitsPerPixel / 8, space: layout.space, bitmapInfo: info,
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

    /// The mean of each channel's own values, a transparent pixel counting as black.
    static func mean(_ layout: Layout) -> [Double] {
        let hasAlpha = ![CGImageAlphaInfo.none, .noneSkipLast].contains(layout.alpha)
        return (0 ..< 3).map { channel in
            var total = 0.0
            for y in 0 ..< layout.height {
                for x in 0 ..< layout.width {
                    total += value(x, y, layout.isGrey ? 0 : channel, in: layout) * (hasAlpha ? opacity(x, y) : 1)
                }
            }
            return total / Double(layout.width * layout.height)
        }
    }

    private func expect(_ rgb: NowPlayingTint.RGB, _ expected: [Double], within levels: Double = 1, sourceLocation: SourceLocation = #_sourceLocation) {
        for (got, want) in zip([rgb.red, rgb.green, rgb.blue], expected) {
            #expect(abs(got - want) * 255 <= levels, "\(rgb) isn't \(expected)", sourceLocation: sourceLocation)
        }
    }

    @Test("It's the mean of the picture's own values, with no colour matching", arguments: layouts)
    func meanOfItsOwnValues(_ layout: Layout) throws {
        let rgb = try #require(NowPlayingArtworkTint.average(Self.picture(layout)))
        expect(rgb, Self.mean(layout))
    }

    @Test("A fully transparent picture is black, whatever colour its clear pixels hold", arguments: [CGImageAlphaInfo.premultipliedLast, .last])
    func fullyTransparent(_ alpha: CGImageAlphaInfo) throws {
        let layout = Layout(testDescription: "clear", space: Self.named(CGColorSpace.sRGB), alpha: alpha)
        let rgb = try #require(NowPlayingArtworkTint.average(Self.picture(layout) { _, _ in 0 }))
        #expect(rgb == NowPlayingTint.RGB(red: 0, green: 0, blue: 0))
    }

    @Test("A palette picture averages the colours it shows")
    func palette() throws {
        // Red, green, blue and white, a quarter each.
        let table: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255]
        let space = try #require(CGColorSpace(indexedBaseSpace: Self.named(CGColorSpace.sRGB), last: 3, colorTable: table))
        try expect(#require(NowPlayingArtworkTint.average(Self.bytes([0, 1, 2, 3], width: 2, height: 2, components: 1, space: space))), [0.5, 0.5, 0.5])
    }

    @Test("CMYK shows as its colour: no ink is white, and all of the black ink is dark")
    func cmyk() throws {
        let space = CGColorSpaceCreateDeviceCMYK()
        try expect(#require(NowPlayingArtworkTint.average(Self.bytes([0, 0, 0, 0], width: 1, height: 1, components: 4, space: space))), [1, 1, 1])
        let black = try #require(NowPlayingArtworkTint.average(Self.bytes([0, 0, 0, 255], width: 1, height: 1, components: 4, space: space)))
        #expect(max(black.red, black.green, black.blue) < 0.2, "\(black)")
    }

    @Test("Artwork keeps its values through the thumbnail, also where its own space can't draw", arguments: [
        ("public.png", "linear grey"), ("public.tiff", "extended linear sRGB, half float"), ("public.png", "Display P3"),
    ])
    func throughTheThumbnail(_ type: String, _ name: String) throws {
        let layout = try #require(Self.layouts.first { $0.testDescription == name })
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        try CGImageDestinationAddImage(destination, Self.picture(layout), nil)
        #expect(CGImageDestinationFinalize(destination))
        let thumbnail = try #require(NowPlayingController.thumbnail(data as Data, maxPixels: NowPlayingController.artworkPixels))
        try expect(#require(NowPlayingArtworkTint.average(thumbnail)), Self.mean(layout), within: 1.5)
    }

    @Test("Nothing in the module uses Core Image, whose every render from idle holds about 150 MB for a second")
    func usesNoCoreImage() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 10, "the module's sources are at \(sources.path)")
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for token in ["import CoreImage", "CIContext", "CIImage", "CIFilter"] {
                #expect(!source.contains(token), "\(file.lastPathComponent) names \(token)")
            }
        }
    }

    /// A picture of 8-bit `components` with no alpha.
    private static func bytes(_ values: [UInt8], width: Int, height: Int, components: Int, space: CGColorSpace) throws -> CGImage {
        let provider = try #require(CGDataProvider(data: Data(values) as CFData))
        return try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: components * 8, bytesPerRow: width * components, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }
}
