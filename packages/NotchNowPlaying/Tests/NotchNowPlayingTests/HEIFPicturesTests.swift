//
//  HEIFPicturesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchNowPlaying
import Testing

/// The coded-size bound on HEIC and AVIF artwork.
///
/// The fixtures in `Fixtures/` are real files: `imageio-*` made by ImageIO's HEIC writer,
/// `avifenc-*` by libavif's `avifenc` 1.4.2 (aom), `heifenc-*` by libheif's `heif-enc` (x265).
/// A `forged-*` one is such a file with every `ispe` box, and a grid's output size, rewritten to
/// the size after "as": ImageIO then declares that size and, without the bound, decodes it.
@Suite("HEIF coded pictures")
struct HEIFPicturesTests {
    typealias Picture = HEIFPictures.Picture

    static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func coded(_ width: Int, _ height: Int, most: (Int, Int)? = nil) -> Picture {
        Picture(width: width, height: height, maxWidth: most?.0 ?? width, maxHeight: most?.1 ?? height, isCoded: true)
    }

    static func canvas(_ width: Int, _ height: Int) -> Picture {
        Picture(width: width, height: height, maxWidth: width, maxHeight: height, isCoded: false)
    }

    private func fits(_ data: Data) -> Bool {
        HEIFPictures.fit(data, maxSide: NowPlayingController.maxArtworkSide, maxArea: NowPlayingController.maxArtworkArea)
    }

    @Test func realHEICAndAVIFAreReadAsTheyAre() throws {
        let heic = try Self.fixture("imageio-64x48.heic")
        // ImageIO's encoder codes a picture this small at 160 by 64, as ffprobe reads it too.
        #expect(HEIFPictures.read(heic) == [Self.coded(160, 64)])

        let grid = try Self.fixture("imageio-grid-1800x1200.heic")
        #expect(HEIFPictures.read(grid) == Array(repeating: Self.coded(512, 512), count: 12) + [Self.canvas(1800, 1200)])

        let alpha = try Self.fixture("avifenc-alpha-300x200.avif")
        #expect(HEIFPictures.read(alpha) == [Self.coded(300, 200, most: (512, 256)), Self.coded(300, 200, most: (512, 256))], "the colour and the alpha plane")

        #expect(HEIFPictures.read(NowPlayingControllerTests.avifFromAvifenc) == [Self.coded(64, 48, most: (64, 64))])

        for data in [heic, grid, alpha, NowPlayingControllerTests.avifFromAvifenc] {
            #expect(fits(data))
            #expect(NowPlayingController.thumbnail(data, maxPixels: 192) != nil)
        }
    }

    @Test(arguments: [
        // x265 codes 4100 at 4104, as ffprobe reads it too.
        ("forged-heifenc-4100x4100-as-64x64.heic", 64, 64, HEIFPicturesTests.coded(4104, 4104)),
        ("forged-avifenc-8193x1-as-64x1.avif", 64, 1, HEIFPicturesTests.coded(8193, 1, most: (16384, 2))),
        ("forged-avifenc-8000x8000-as-64x64.avif", 64, 64, HEIFPicturesTests.coded(8000, 8000, most: (8192, 8192))),
    ])
    func aForgedHeaderOverATooLargeCodedPictureIsRefused(name: String, width: Int, height: Int, picture: Picture) throws {
        let data = try Self.fixture(name)
        let declared = try #require(NowPlayingController.declaredSize(data))
        #expect(declared.width == width && declared.height == height, "the header's forged size passes the header's caps")

        #expect(HEIFPictures.read(data) == [picture], "the coded picture, as the stream states it")
        #expect(!fits(data))
        #expect(NowPlayingController.thumbnail(data, maxPixels: 192) == nil)
    }

    @Test func aForgedGridIsBoundedByItsTiles() throws {
        let data = try Self.fixture("forged-imageio-grid-4200x4200-as-64x64.heic")
        let pictures = try #require(HEIFPictures.read(data))

        #expect(pictures == Array(repeating: Self.coded(896, 704), count: 30) + [Self.canvas(64, 64)], "every tile's own stream, whatever its ispe says")
        let tiles = 30 * 896 * 704
        #expect(tiles > NowPlayingController.maxArtworkArea, "more than one picture's cap in all")
        #expect(tiles <= HEIFPictures.codedAreaAllowance * NowPlayingController.maxArtworkArea, "within the allowance for tiles")
        #expect(fits(data))
        #expect(!HEIFPictures.fit(data, maxSide: 8192, maxArea: tiles / HEIFPictures.codedAreaAllowance - 1), "the tiles together are what's bounded")
    }

    /// `data` with every `ispe` box's size set to `width` by `height`, and nothing else.
    static func forgingSizes(_ data: Data, width: UInt32, height: UInt32) -> Data {
        var bytes = [UInt8](data)
        var at = 0
        while let found = bytes[at...].firstRange(of: Array("ispe".utf8)) {
            // After the type: version and flags, then the width and the height.
            let size = found.upperBound + 4
            for (index, value) in [width, height].enumerated() {
                withUnsafeBytes(of: value.bigEndian) { bytes.replaceSubrange(size + 4 * index ..< size + 4 * index + 4, with: $0) }
            }
            at = found.upperBound
        }
        return Data(bytes)
    }

    @Test func aGridsCanvasIsReadFromTheGridNotItsHeader() throws {
        // ImageIO itself won't read this one: its canvas and its ispe disagree.
        let data = Self.forgingSizes(try Self.fixture("imageio-grid-1800x1200.heic"), width: 64, height: 64)

        #expect(HEIFPictures.read(data) == Array(repeating: Self.coded(512, 512), count: 12) + [Self.canvas(1800, 1200)])
        #expect(!HEIFPictures.fit(data, maxSide: 1799, maxArea: NowPlayingController.maxArtworkArea), "the canvas is what's over the side")
    }

    /// `data` with its `iloc` box replaced by one naming item 1 with `extents` extents of
    /// zero bytes each: offset, length and base sizes 0, so each extent is the whole file.
    static func withZeroByteExtents(_ data: Data, extents: UInt16) throws -> Data {
        var bytes = [UInt8](data)
        func size(at index: Int) -> Int {
            bytes[index ..< index + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        let iloc = try #require(bytes.firstRange(of: Array("iloc".utf8))).lowerBound - 4
        let meta = try #require(bytes.firstRange(of: Array("meta".utf8))).lowerBound - 4
        // Version 0; offset and length sizes 0; base offset size 0; one item; item 1, data
        // reference 0, then the extent count and no bytes for the extents themselves.
        let body: [UInt8] = [0, 0, 0, 0, 0x00, 0x00, 0, 1, 0, 1, 0, 0, UInt8(extents >> 8), UInt8(extents & 0xFF)]
        let box = withUnsafeBytes(of: UInt32(8 + body.count).bigEndian, Array.init) + Array("iloc".utf8) + body
        let change = box.count - size(at: iloc)
        bytes.replaceSubrange(iloc ..< iloc + size(at: iloc), with: box)
        withUnsafeBytes(of: UInt32(size(at: meta) + change).bigEndian) { bytes.replaceSubrange(meta ..< meta + 4, with: $0) }
        return Data(bytes)
    }

    @Test(.timeLimit(.minutes(1))) func extentsThatClaimMoreThanTheFileAreRefusedBeforeTheyreJoined() throws {
        let heic = try Self.fixture("imageio-64x48.heic")
        let forged = try Self.withZeroByteExtents(heic, extents: .max)

        // 65,535 extents of the whole file: about 31 MB for this 477-byte file, 6.5 GB for a
        // 100 KB one, if joined.
        #expect(throws: HEIFItemDataOverrun.self) { try HEIFFile([UInt8](forged)).pictures() }
        #expect(HEIFPictures.read(forged) == nil)
        #expect(NowPlayingController.thumbnail(forged, maxPixels: 192) == nil)

        // One whole-file extent is no more than the file: read, though it isn't a picture.
        #expect(throws: HEIFUnreadable.self) { try HEIFFile([UInt8](Self.withZeroByteExtents(heic, extents: 1))).pictures() }
    }

    @Test func theFilesItemsTogetherJoinNoMoreThanTheFile() throws {
        // Two items, each the whole file once: each is no more than the file, but together
        // they are.
        let file = HEIFFile([UInt8](try Self.fixture("imageio-64x48.heic")))
        let whole = [HEIFFile.Extent(method: 0, offset: 0, length: 0)]
        #expect(try file.data(of: whole, itemData: nil).count == file.bytes.count)
        #expect(throws: HEIFItemDataOverrun.self) { try file.data(of: whole, itemData: nil) }

        let budget = HEIFDataBudget(10)
        try budget.take(6)
        #expect(throws: HEIFItemDataOverrun.self) { try budget.take(5) }
        try budget.take(4)
        #expect(budget.remaining == 0)
    }

    @Test func theCapsAreTheArtworkCaps() {
        func fits(_ pictures: [Picture]) -> Bool {
            HEIFPictures.fit(pictures, maxSide: NowPlayingController.maxArtworkSide, maxArea: NowPlayingController.maxArtworkArea)
        }
        #expect(fits([Self.coded(8192, 2048)]), "16 MP exactly")
        #expect(!fits([Self.coded(8192, 2049)]))
        #expect(!fits([Self.coded(8193, 1)]))
        #expect(!fits([Self.coded(100, 100, most: (16384, 128))]), "an AV1 stream whose frames could state more than the side cap")
        #expect(!fits([Self.canvas(8192, 2049)]), "a canvas is capped as a picture")
        #expect(fits([Self.coded(4096, 4096), Self.coded(4096, 4096)]), "two pictures' caps in all")
        #expect(!fits([Self.coded(4096, 4096), Self.coded(4096, 4096), Self.coded(1, 1)]), "past the coded allowance")
        #expect(fits([Self.coded(4096, 4096), Self.coded(4096, 4096), Self.canvas(4096, 4096)]), "canvases aren't in the coded total")
        #expect(!fits([]))
        #expect(!fits([Self.coded(0, 48)]))
    }

    @Test func whatCantBeReadIsRefused() throws {
        let heic = try Self.fixture("imageio-64x48.heic")
        #expect(HEIFPictures.read(Data()) == nil)
        #expect(HEIFPictures.read(heic.prefix(heic.count - 10)) == nil, "an extent past the end")
        #expect(HEIFPictures.read(heic.prefix(200)) == nil, "a box past the end")

        // An item type it doesn't know: the image's only item renamed.
        var unknown = heic
        let infe = try #require(unknown.range(of: Data("hvc1".utf8)))
        unknown.replaceSubrange(infe, with: Data("xyzw".utf8))
        #expect(HEIFPictures.read(unknown) == nil)

        // An image sequence.
        var sequence = heic
        sequence.append(contentsOf: [0, 0, 0, 8] + Array("moov".utf8))
        #expect(HEIFPictures.read(sequence) == nil)
        #expect(!fits(sequence))
    }
}
