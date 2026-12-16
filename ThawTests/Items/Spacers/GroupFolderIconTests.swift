//
//  GroupFolderIconTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ImageIO
import Foundation
import Testing
@testable import Thaw

/// GRP-003: a folder icon can be text or emoji, or a picture Rebrab re-encoded into its own folder and names by file
/// name only; an old style decodes unchanged, and a style from anywhere can't make Rebrab read a path of its choosing.
@MainActor
@Suite("Group folder icons", .serialized, .scratchDefaults)
struct GroupFolderIconTests {
    private typealias Style = GroupFolders.Style

    /// A fresh folder of its own under the temporary folder, and a scratch file path beside it.
    private func scratchFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "GroupFolderIconTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func png(width: Int, height: Int, at url: URL) throws {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    @Test("A style saved before text and pictures decodes as it was, and saves back the same keys")
    func anOldStyleDecodesUnchanged() {
        let old = ["symbol": "star", "color": "#FF0000"]
        let style = Style.decoded(from: old)
        #expect(style.symbol == "star")
        #expect(style.color != nil)
        #expect(style.text == nil)
        #expect(style.imageName == nil)
        #expect(style.encoded == old)
        #expect(Style.decoded(from: [:]) == Style())
        #expect(style.icon(in: FileManager.default.temporaryDirectory) == .symbol("star"))
    }

    @Test("An imported style naming ../x or an absolute path names no picture, and draws its symbol")
    func aNameOutsideTheFolderFallsBack() throws {
        let folder = try scratchFolder()
        for name in ["../x", "/etc/passwd", "../\(UUID().uuidString).png", "\(UUID().uuidString).png/../../x"] {
            #expect(Style.decoded(from: ["symbol": "star", "image": name]).imageName == nil)
            // A style built some other way still resolves nothing outside the folder.
            #expect(Style(symbol: "star", imageName: name).icon(in: folder) == .symbol("star"))
            #expect(GroupFolderIcons.fileURL(forName: name, in: folder) == nil)
        }
    }

    @Test("A Rebrab-shaped name that is a symlink out of the folder resolves nothing")
    func aSymlinkOutOfTheFolderFallsBack() throws {
        let folder = try scratchFolder()
        let outside = try scratchFolder().appending(path: "secret.png")
        try png(width: 4, height: 4, at: outside)
        let name = UUID().uuidString + ".png"
        try FileManager.default.createSymbolicLink(at: folder.appending(path: name), withDestinationURL: outside)
        #expect(GroupFolderIcons.fileURL(forName: name, in: folder) == nil)
        #expect(Style(symbol: "star", imageName: name).icon(in: folder) == .symbol("star"))
    }

    @Test("A picked picture is re-encoded as a small PNG named by a UUID, and the folder icon shows it")
    func aPickedPictureIsReencoded() throws {
        let folder = try scratchFolder()
        let source = try scratchFolder().appending(path: "big.png")
        try png(width: 1200, height: 600, at: source)
        let name = try GroupFolderIcons.importImage(from: source, into: folder)
        #expect(GroupFolderIcons.isOwnName(name))
        let url = try #require(GroupFolderIcons.fileURL(forName: name, in: folder))
        let rep = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
        #expect(max(rep.pixelsWide, rep.pixelsHigh) <= GroupFolderIcons.maximumPixelSize)
        #expect(try Data(contentsOf: url) != Data(contentsOf: source))
        #expect(Style(imageName: name).icon(in: folder) == .image(url))
        #expect(Style(text: "AB", imageName: name).icon(in: folder) == .image(url), "a picture wins over text")
    }

    @Test("A damaged folder picture keeps the folder accessible by text or symbol")
    func damagedImageFallsBack() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = UUID().uuidString + ".png"
        try Data("invalid".utf8).write(to: folder.appending(path: name))
        let text = try #require(GroupFolders.iconImage(for: Style(text: "AB", imageName: name), in: folder))
        #expect(text.accessibilityDescription == "AB")
        let symbol = try #require(GroupFolders.iconImage(for: Style(symbol: "folder", imageName: name), in: folder))
        #expect(symbol.isTemplate)
    }

    @Test("A panoramic folder picture stays within one icon's width")
    func wideImageFits() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = UUID().uuidString + ".png"
        try png(width: 256, height: 4, at: folder.appending(path: name))
        let image = try #require(GroupFolderIcons.image(named: name, in: folder))
        #expect(image.size.width <= 48 && image.size.height <= 16)
        #expect(image.size.width / image.size.height == 64)
    }

    @Test("A file over 10 MB, or one that isn't an image, is refused with a plain notice and leaves nothing")
    func aBadFileIsRefused() throws {
        let folder = try scratchFolder()
        let huge = try scratchFolder().appending(path: "huge.png")
        try Data(count: GroupFolderIcons.maximumFileBytes + 1).write(to: huge)
        #expect(throws: GroupFolderIcons.ImportError.tooLarge) { try GroupFolderIcons.importImage(from: huge, into: folder) }
        let text = try scratchFolder().appending(path: "notes.png")
        try Data("not an image".utf8).write(to: text)
        #expect(throws: GroupFolderIcons.ImportError.unreadable) { try GroupFolderIcons.importImage(from: text, into: folder) }
        #expect(GroupFolderIcons.ImportError.unreadable.errorDescription?.isEmpty == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test("A picture whose header claims more than 8192 px on a side, or 64 MP, is refused before it is decoded")
    func aPictureClaimingTooManyPixelsIsRefused() throws {
        #expect(GroupFolderIcons.fitsDecodeLimits(width: 8192, height: 7812))
        #expect(!GroupFolderIcons.fitsDecodeLimits(width: 8192, height: 7813), "over 64 MP")
        #expect(!GroupFolderIcons.fitsDecodeLimits(width: 8193, height: 1))
        #expect(!GroupFolderIcons.fitsDecodeLimits(width: 1, height: 8193))
        #expect(!GroupFolderIcons.fitsDecodeLimits(width: 30000, height: 30000))
        #expect(!GroupFolderIcons.fitsDecodeLimits(width: 0, height: 16))

        let folder = try scratchFolder()
        // Real PNGs a few KB on disk, one with a long side and one just over 64 MP; ImageIO reads their sizes and would
        // decode both, in under a second and a few hundred MB, so a build without the check saves them instead.
        for (width, height) in [(9000, 1), (8192, 7813)] {
            let source = try scratchFolder().appending(path: "sparse-\(width)x\(height).png")
            try Self.sparsePNG(width: width, height: height).write(to: source)
            let imageSource = try #require(CGImageSourceCreateWithURL(source as CFURL, nil))
            let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
            #expect(properties?[kCGImagePropertyPixelWidth] as? Int == width, "ImageIO reads the file's real size")
            #expect(properties?[kCGImagePropertyPixelHeight] as? Int == height)
            #expect(throws: GroupFolderIcons.ImportError.tooLarge) { try GroupFolderIcons.importImage(from: source, into: folder) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    /// A real 1-bit grayscale PNG of black rows, a few KB however many pixels it has.
    private static func sparsePNG(width: Int, height: Int) throws -> Data {
        func bigEndian(_ value: UInt32) -> [UInt8] { (0 ..< 4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * UInt32($0))) } }
        func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
            let body = Array(type.utf8) + data
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in body {
                crc ^= UInt32(byte)
                for _ in 0 ..< 8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
            }
            return bigEndian(UInt32(data.count)) + body + bigEndian(~crc)
        }
        // Each row is a filter byte and the packed bits, all zero; the zlib stream wraps the deflated rows.
        let rows = Data(count: (1 + (width + 7) / 8) * height)
        let deflated = try [UInt8]((rows as NSData).compressed(using: .zlib) as Data)
        var sumA: UInt32 = 1, sumB: UInt32 = 0
        for byte in rows {
            sumA = (sumA + UInt32(byte)) % 65521
            sumB = (sumB + sumA) % 65521
        }
        let header = bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + [1, 0, 0, 0, 0]
        let idat: [UInt8] = [0x78, 0x01] + deflated + bigEndian(sumB << 16 | sumA)
        return Data([137, 80, 78, 71, 13, 10, 26, 10] + chunk("IHDR", header) + chunk("IDAT", idat) + chunk("IEND", []))
    }

    @Test("Clean-up deletes only Rebrab's own pictures that no style names")
    func cleanUpTouchesOnlyOwnFiles() throws {
        let folder = try scratchFolder()
        let kept = UUID().uuidString + ".png", dropped = UUID().uuidString + ".png"
        for name in [kept, dropped, "notes.png", "readme.txt"] {
            try png(width: 2, height: 2, at: folder.appending(path: name))
        }
        GroupFolderIcons.removeUnreferenced(keeping: [kept], in: folder)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == [kept, "notes.png", "readme.txt"])
        GroupFolderIcons.remove("notes.png", in: folder)
        GroupFolderIcons.remove("../\(kept)", in: folder)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == [kept, "notes.png", "readme.txt"])
        GroupFolderIcons.remove(kept, in: folder)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["notes.png", "readme.txt"])
    }

    @Test("Replacing or clearing a folder's picture deletes the old file, and a deleted group's picture goes with it")
    func replacedAndDeletedPicturesAreRemoved() throws {
        let folder = try scratchFolder()
        let source = try scratchFolder().appending(path: "pick.png")
        try png(width: 32, height: 32, at: source)
        let group = UUID(), other = UUID()
        Defaults.store.set([group.uuidString, other.uuidString], forKey: "MenuBarItemGroupManager.folderGroups")
        let folders = GroupFolders(iconDirectory: folder)
        let files = { try FileManager.default.contentsOfDirectory(atPath: folder.path) }

        let first = try GroupFolderIcons.importImage(from: source, into: folder)
        folders.setStyle(Style(imageName: first), for: group)
        let stored = Defaults.store.dictionary(forKey: "MenuBarItemGroupManager.folderStyles") as? [String: [String: String]]
        #expect(stored?[group.uuidString]?["image"] == first, "the saved style names the file only")
        #expect(GroupFolders(iconDirectory: folder).style(for: group).imageName == first)

        let second = try GroupFolderIcons.importImage(from: source, into: folder)
        folders.setStyle(Style(imageName: second), for: group)
        #expect(try files() == [second])
        folders.setStyle(Style(text: "AB"), for: group)
        #expect(try files().isEmpty)

        let third = try GroupFolderIcons.importImage(from: source, into: folder)
        folders.setStyle(Style(imageName: third), for: other)
        folders.forgetStyles(keeping: [group])
        #expect(try files().isEmpty)
        #expect(folders.style(for: group).text == "AB")
        #expect(folders.style(for: other) == Style())
    }

    @Test("Text is cleaned as display text is, and capped at 3 characters, or 2 emoji")
    func textIsCleanedAndCapped() {
        #expect(Style.folderText("Work") == "Wor")
        #expect(Style.folderText("🚀🌙⭐️") == "🚀🌙")
        #expect(Style.folderText("\u{202E}ab\u{200B}c\n") == "abc")
        #expect(Style.folderText("\u{E0067}\u{E0062}x") == "x", "a stray tag is dropped")
        #expect(Style.folderText("🏴\u{E0067}\u{E0062}") == "🏴", "an unterminated tag run is dropped")
        #expect(Style.folderText("🚀\u{E0067}\u{E007F}") == "🚀", "tags after anything but 🏴 are dropped")
        #expect(Style.folderText("\u{200D}") == nil, "a lone joiner is dropped")
        #expect(Style.folderText("a\u{200D}b") == "ab")
        #expect(Style.folderText("🚀\u{200D}a") == "🚀a", "a joiner between an emoji and a letter is dropped")
        #expect(Style.folderText("1\u{200D}2") == "12", "a joiner between digits is dropped")
        let england = "🏴\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"
        for emoji in ["👩\u{200D}👩\u{200D}👧\u{200D}👦", "👋🏽", "1\u{FE0F}\u{20E3}", "🇫🇷", england] {
            #expect(emoji.count == 1)
            #expect(Style.folderText(emoji) == emoji, "\(emoji) is kept whole")
            #expect(Style.folderText(emoji + emoji + emoji) == emoji + emoji, "\(emoji) is capped at 2")
        }
        #expect(ItemSiblingLabels.cleaned("👩\u{200D}👧") == "👩👧", "item labels are cleaned as before")
        #expect(Style.folderText("  \u{0007} ") == nil)
        #expect(Style.decoded(from: ["text": "\u{202E}Hello"]).text == "Hel", "imported text is cleaned too")
    }

    @Test("A text icon carries its text for VoiceOver, and an emoji keeps its colors")
    func aTextIconIsLabelled() {
        let plain = GroupFolders.textImage("AB", color: nil)
        #expect(plain.accessibilityDescription == "AB")
        #expect(plain.isTemplate)
        #expect(!GroupFolders.textImage("🚀", color: nil).isTemplate)
        #expect(!GroupFolders.textImage("AB", color: .systemBlue).isTemplate)
        #expect(Style(text: "AB").icon(in: FileManager.default.temporaryDirectory) == .text("AB"))
    }
}
