//
//  ClipboardIconTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import CoreText
import Foundation
import ImageIO
@testable import NotchClipboard
import Testing
import UniformTypeIdentifiers

@Suite("Clipboard row icons")
struct ClipboardIconTests {
    /// How a HEIC file names a thumbnail. ImageIO can't be asked: with no
    /// thumbnail to return, it makes one.
    private static let thumbnail = Data("thmb".utf8)
    private static let red = CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
    private static let blue = CGColor(red: 0.1, green: 0.1, blue: 0.9, alpha: 1)

    private static func picture(_ width: Int, _ height: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        draw(context)
        return try #require(context.makeImage())
    }

    private static func filled(_ width: Int, _ height: Int, _ color: CGColor) throws -> CGImage {
        try picture(width, height) { context in
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// Lines too fine for a thumbnail, so an icon made from one differs from
    /// an icon made from the picture.
    private static func detailed(_ width: Int, _ height: Int) throws -> CGImage {
        try picture(width, height) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(red)
            for x in stride(from: 0, to: width, by: 7) {
                context.fill(CGRect(x: x, y: 0, width: 1 + x * 5 / width, height: height))
            }
        }
    }

    private static func file(_ image: CGImage, _ type: UTType, thumbnail: Bool = false) throws -> Data {
        let bytes = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil))
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85, kCGImageDestinationEmbedThumbnail: thumbnail]
        CGImageDestinationAddImage(output, image, options as CFDictionary)
        try #require(CGImageDestinationFinalize(output))
        return bytes as Data
    }

    private static func pixels(_ image: CGImage?) throws -> [UInt8] {
        let image = try #require(image)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    /// The middle pixel's red, green and blue.
    private static func middle(_ image: CGImage?) throws -> [Int] {
        let image = try #require(image)
        let start = (image.height / 2 * image.width + image.width / 2) * 4
        return try pixels(image)[start ..< start + 3].map(Int.init)
    }

    /// A red JPEG that carries a blue picture's thumbnail in its Exif block.
    private static func planted() throws -> Data {
        /// The blocks before the scan, by marker, and everything after them.
        func split(_ file: Data) -> (blocks: [(marker: UInt8, bytes: Data)], scan: Data) {
            let file = [UInt8](file)
            var blocks = [(marker: UInt8, bytes: Data)](), start = 2
            while file[start + 1] != 0xDA {
                let end = start + 2 + (Int(file[start + 2]) * 256 + Int(file[start + 3]))
                blocks.append((file[start + 1], Data(file[start ..< end])))
                start = end
            }
            return (blocks, Data(file[start...]))
        }
        let picture = try split(file(filled(800, 600, red), .jpeg))
        let foreign = try split(file(filled(800, 600, blue), .jpeg, thumbnail: true))
        let exif = try #require(foreign.blocks.first { $0.marker == 0xE1 }).bytes
        return Data([0xFF, 0xD8]) + exif + picture.blocks.filter { $0.marker != 0xE1 }.reduce(Data()) { $0 + $1.bytes } + picture.scan
    }

    @Test("A row's icon comes from the thumbnail stored with the picture, not from decoding the picture")
    func iconUsesStoredThumbnail() throws {
        let stored = try #require(ClipboardImage.encode(Self.file(Self.detailed(2000, 1200), .png)))
        #expect(stored.range(of: Self.thumbnail) != nil)
        let icon = try #require(ClipboardImage.icon(ofStored: stored)), full = try #require(ClipboardImage.preview(stored, edge: 96))
        #expect(icon.width == full.width && icon.height == full.height)
        #expect(try Self.pixels(icon) != Self.pixels(full), "The same pixels mean the whole picture was decoded")
    }

    @Test("An icon shows its picture", arguments: [(1280, 800), (900, 2400), (40, 30)])
    func iconShowsPicture(_ width: Int, _ height: Int) throws {
        let stored = try #require(ClipboardImage.encode(Self.file(Self.filled(width, height, Self.red), .png)))
        let icon = try Self.middle(ClipboardImage.icon(ofStored: stored)), full = try Self.middle(ClipboardImage.preview(stored, edge: 96))
        #expect(zip(icon, full).allSatisfy { abs($0 - $1) <= 8 }, "\(icon) against \(full)")
    }

    @Test("See-through parts of a picture stay see-through in its icon")
    func iconKeepsTransparency() throws {
        let ring = try Self.picture(1200, 1200) { context in
            context.setFillColor(Self.red)
            context.fillEllipse(in: CGRect(x: 100, y: 100, width: 1000, height: 1000))
        }
        let stored = try #require(ClipboardImage.encode(Self.file(ring, .png)))
        let icon = ClipboardImage.icon(ofStored: stored)
        #expect(try Self.pixels(icon).prefix(4) == [0, 0, 0, 0])
        #expect(try Self.pixels(icon) == Self.pixels(ClipboardImage.preview(stored, edge: 96)))
    }

    @Test("A picture stored before thumbnails keeps the icon it had")
    func olderItemKeepsItsIcon() throws {
        let stored = try Self.file(Self.detailed(2000, 1200), .heic)
        #expect(stored.range(of: Self.thumbnail) == nil)
        #expect(try Self.pixels(ClipboardImage.icon(ofStored: stored)) == Self.pixels(ClipboardImage.preview(stored, edge: 96)))
    }

    @Test("A thumbnail planted in a copied file is never shown, stored or pasted")
    func plantedThumbnailIsIgnored() throws {
        let file = try Self.planted()
        let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
        let trusting = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary
        let planted = try Self.middle(CGImageSourceCreateThumbnailAtIndex(source, 0, trusting))
        try #require(planted[2] > 180 && planted[0] < 80, "The fixture carries no blue thumbnail")

        let stored = try #require(ClipboardImage.encode(file))
        let pasted = try #require(Clip.image(stored).export().first?["public.png"])
        for shown in [ClipboardImage.icon(ofStored: stored), ClipboardImage.icon(ofStored: file), ClipboardImage.preview(pasted, edge: 96)] {
            let color = try Self.middle(shown)
            #expect(color[0] > 180 && color[2] < 80, "\(color)")
        }
    }

    @Test("The thumbnail stays in the encrypted item, and only the full picture leaves it")
    func thumbnailNeverLeaves() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let copied = try Self.file(Self.detailed(2000, 1200), .png)
        let stored = try #require(ClipboardImage.encode(copied))
        let clip = Clip.image(stored), permit = fixture.gate.issue()
        var settings = ClipboardSettings.authorized
        settings.images = true
        try fixture.store.record(clip, app: nil, now: .now, settings: settings, permit: permit)
        for url in try FileManager.default.contentsOfDirectory(at: fixture.path, includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: url).range(of: Self.thumbnail) == nil, "\(url.lastPathComponent)")
        }
        let row = try #require(fixture.store.rows(now: .now, settings: settings, permit: permit).first)
        #expect(try row.bytes == PropertyListEncoder().encode(clip).count && row.bytes > stored.count)

        // Copy and paste write export(). A drag hands out the same bytes.
        // It is exactly what the picture gives when no thumbnail was stored.
        let contents = try clip.export()
        let plain = try Self.file(#require(ClipboardImage.preview(copied, edge: 4096)), .heic)
        #expect(plain.range(of: Self.thumbnail) == nil)
        #expect(try contents == Clip.image(plain).export())
        let png = try #require(contents.first?["public.png"])
        var dragged: Data?
        ClipTransfer(row, permit: permit, store: fixture.store).provide(index: 0, type: "public.png", now: .now) {
            dragged = $0
            return true
        }
        #expect(dragged == png)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        let full = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(full.width == 2000 && full.height == 1200)
    }

    @Test("Text too small for the thumbnail is still recognized")
    func recognitionReadsWholePicture() async throws {
        let image = try Self.picture(1600, 1000) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000))
            let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
            let words = NSAttributedString(string: "Summer Garden", attributes: [.init(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 700, y: 480)
            CTLineDraw(CTLineCreateWithAttributedString(words), context)
        }
        let stored = try #require(ClipboardImage.encode(Self.file(image, .png)))
        let text = try await VisionQueue.run { try ClipboardImage.recognize(stored) }
        #expect(text.localizedCaseInsensitiveContains("garden"))
    }

    @Test("Bytes that aren't a picture have no icon", arguments: [0, 64, 4096])
    func junkHasNoIcon(_ length: Int) {
        #expect(ClipboardImage.icon(ofStored: Data(repeating: 65, count: length)) == nil)
    }
}
