//
//  ClipboardMediaTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreText
import CryptoKit
import Foundation
import ImageIO
@testable import NotchClipboard
import Testing
import UniformTypeIdentifiers

@Suite("Clipboard media, filtering and exports")
struct ClipboardMediaTests {
    @Test func richTextAndFilesRequireTheirOwnSwitches() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let board = FakeBoard()
        var request = ClipboardRequest(settings: .authorized, previous: 2, context: nil, permit: fixture.gate.issue())
        board.types = [[ClipboardFilter.text, ClipboardFilter.rich]]
        let rtf = Data(#"{\rtf1 harmless}"#.utf8)
        board.values[ClipboardFilter.rich] = rtf
        #expect(try request.read(board).clip == .text("harmless"))
        #expect(!board.reads.contains(ClipboardFilter.rich))
        request.settings.richText = true
        let rich = try #require(request.read(board).clip)
        #expect(rich == .rich("harmless", rtf))
        #expect(try rich.export().first?[ClipboardFilter.rich] == rtf)

        let file = fixture.path.appending(component: "fixture.txt")
        try FileManager.default.createDirectory(at: fixture.path, withIntermediateDirectories: true)
        let secret = Data("FILE-CONTENTS-NEVER-READ".utf8)
        try secret.write(to: file)
        board.types = [[ClipboardFilter.file, ClipboardFilter.text]]
        board.values[ClipboardFilter.file] = file.dataRepresentation
        #expect(try request.read(board).clip == nil)
        #expect(!board.reads.contains(ClipboardFilter.file))
        request.settings.files = true
        let clip = try #require(request.read(board).clip)
        #expect(clip.kind == .file)
        #expect(clip.indexText == "fixture.txt")
        #expect(try PropertyListEncoder().encode(clip).range(of: secret) == nil)
        let bytes = try #require(clip.export().first?[ClipboardFilter.file])
        #expect(URL(dataRepresentation: bytes, relativeTo: nil)?.lastPathComponent == "fixture.txt")
        board.values[ClipboardFilter.file] = Data("https://example.org/file".utf8)
        #expect(try request.read(board).clip == nil)
    }

    @Test func onDeviceImageAndRecognizedTextBackfill() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let context = try #require(CGContext(
            data: nil, width: 512, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 128))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let board = FakeBoard()
        board.types = [["public.png"]]
        board.values["public.png"] = data as Data
        var request = ClipboardRequest(settings: .authorized, previous: 8, context: nil, permit: fixture.gate.issue())
        #expect(try request.read(board).clip == nil)
        #expect(board.reads.isEmpty)
        request.settings.images = true
        let clip = try #require(request.read(board).clip)
        #expect(clip.kind == .image)
        #expect(try clip.export().first?["public.png"] != nil)
        if case let .image(bytes) = clip {
            #expect(ClipboardImage.preview(bytes, edge: 96)?.width == 96)
            #expect(try await VisionQueue.run { try ClipboardImage.recognize(bytes) }.isEmpty)
        }
        let store = fixture.store
        let permit = fixture.gate.issue()
        try store.record(clip, app: nil, now: .now, settings: request.settings, permit: permit)
        let initial = try #require(store.rows(now: .now, settings: request.settings, permit: permit).first)
        #expect(initial.recognized == nil)
        try store.edit(initial.id, .recognize("synthetic recognized text"), now: .now, settings: request.settings, permit: permit)
        let row = try #require(store.rows(now: .now, settings: request.settings, permit: permit).first)
        #expect(row.matches("kind:image recognized"))
        #expect(row.id != initial.id)
        #expect(try store.item(row.id, now: .now, permit: permit) == clip)
    }

    @Test func recognizesRenderedWordsOnDevice() async throws {
        let context = try #require(CGContext(
            data: nil, width: 960, height: 192, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 960, height: 192))
        let words = NSAttributedString(string: "Summer Garden", attributes: [
            .font: CTFontCreateWithName("Helvetica" as CFString, 86, nil),
        ])
        context.textPosition = CGPoint(x: 72, y: 64)
        CTLineDraw(CTLineCreateWithAttributedString(words), context)
        let image = try #require(context.makeImage())
        let png = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        try #require(CGImageDestinationFinalize(output))
        let encoded = try #require(ClipboardImage.encode(png as Data))
        let gate = ClipboardGate { true }
        let permit = gate.issue()
        let accurate = try await VisionQueue.run { try ClipboardImage.recognize(encoded, permit: permit) }
        #expect(accurate.localizedCaseInsensitiveContains("garden"))
        let software = try await VisionQueue.run { try ClipboardImage.read(image, software: true) }
        #expect(software.localizedCaseInsensitiveContains("garden"))
        gate.invalidate()
        #expect(throws: ClipboardFailure.revoked) { try ClipboardImage.recognize(encoded, permit: permit) }
        #expect(throws: ClipboardFailure.invalid) { try ClipboardImage.recognize(Data()) }
    }

    @Test func localRetryRespectsRevocationAndFiltersBothResults() throws {
        var attempts = [Bool]()
        let words = try ClipboardImage.recognize { software in
            attempts.append(software)
            guard software else { throw ClipboardFailure.unavailable }
            return "Summer Garden"
        }
        #expect(words == "Summer Garden")
        #expect(attempts == [false, true])
        for fallback in [false, true] {
            let text = try ClipboardImage.recognize { software in
                guard software == fallback else { throw ClipboardFailure.unavailable }
                return "password=excluded"
            }
            #expect(text.isEmpty)
        }
        attempts.removeAll()
        #expect(throws: ClipboardFailure.revoked) {
            try ClipboardImage.recognize { software in
                attempts.append(software)
                throw ClipboardFailure.revoked
            }
        }
        #expect(attempts == [false])
        #expect(throws: ClipboardFailure.unavailable) {
            try ClipboardImage.recognize { _ in throw ClipboardFailure.unavailable }
        }
    }

    @Test func refusalsAndBounds() throws {
        let board = FakeBoard()
        let gate = ClipboardGate { true }
        let request = ClipboardRequest(settings: .authorized, previous: 0, context: nil, permit: gate.issue())
        for value in ["123456", "password=hunter", "-----BEGIN PRIVATE KEY-----", "ghp_xxxxxxxxxxxxxxxxxx", ""] {
            board.values[ClipboardFilter.text] = Data(value.utf8)
            #expect(try request.read(board).clip == nil)
        }
        board.values[ClipboardFilter.text] = Data(repeating: 0x20, count: Clip.textLimit + 1)
        #expect(try request.read(board).clip == nil)
        board.values[ClipboardFilter.text] = Data([0xFF, 0xF8])
        #expect(try request.read(board).clip == nil)
        for types in [[String](), ["public.text"], ["private\nname"], Array(repeating: "public.url", count: 65)] {
            board.types = [types]
            #expect(try request.read(board).clip == nil)
        }
        board.types = [["org.nspasteboard.ConcealedType"]]
        #expect(throws: ClipboardFailure.unsafePaste) { try PriorClipboard.snapshot(board, permit: gate.issue()) }
        board.types = [[ClipboardFilter.text]]
        board.values[ClipboardFilter.text] = Data("fixture".utf8)
        let snapshot = try PriorClipboard.snapshot(board, permit: gate.issue())
        #expect(snapshot.contents.first == board.values)
        board.onRead = { board.count += 1 }
        #expect(throws: ClipboardFailure.unsafePaste) { try PriorClipboard.snapshot(board, permit: gate.issue()) }
        let preview = ClipRow.bounded(String(repeating: "a", count: Clip.indexLimit - 1) + "✓")
        #expect(preview.utf8.count == Clip.indexLimit - 1)
        #expect(!ClipboardSettings.validIdentifier("an app"))
        #expect(!ClipboardSettings.validIdentifier("a.🚀"))
    }

    @Test func transferRequiresDeliveredRepresentationAndExactRevision() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let permit = fixture.gate.issue()
        let settings = ClipboardSettings()
        try store.record(.text("fixture"), app: nil, now: .now, settings: settings, permit: permit)
        let row = try #require(store.rows(now: .now, settings: settings, permit: permit).first)
        let empty = ClipTransfer(row, permit: permit, store: store)
        #expect(!empty.finish(accepted: true))
        let cancelled = ClipTransfer(row, permit: permit, store: store)
        cancelled.provide(index: 0, type: ClipboardFilter.text, now: .now) { $0 == Data("fixture".utf8) }
        #expect(!cancelled.finish(accepted: false))
        #expect(!cancelled.finish(accepted: true))
        let accepted = ClipTransfer(row, permit: permit, store: store)
        accepted.provide(index: 0, type: ClipboardFilter.text, now: .now) { $0 == Data("fixture".utf8) }
        #expect(accepted.finish(accepted: true))
        #expect(!accepted.finish(accepted: true))
        let stale = ClipTransfer(row, permit: permit, store: store)
        try store.edit(row.id, .pin, now: .now, settings: settings, permit: permit)
        var leaked = false
        stale.provide(index: 0, type: ClipboardFilter.text, now: .now) { _ in leaked = true; return true }
        #expect(!leaked)
        #expect(!stale.finish(accepted: true))
        #expect(throws: ClipboardFailure.stale) {
            try store.edit(row.id, .delete, now: .now, settings: settings, permit: permit)
        }
        let pinned = try #require(store.rows(now: .now, settings: settings, permit: permit).first)
        let revoked = ClipTransfer(pinned, permit: permit, store: store)
        fixture.gate.invalidate()
        revoked.provide(index: 0, type: ClipboardFilter.text, now: .now) { _ in leaked = true; return true }
        #expect(!leaked)
    }
}

extension ClipboardMediaTests {
    @Test @MainActor func isolatedPasteboardReturnsTheActualWriteCount() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("NotchClipboardTests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let first = try Clip.text("first").export()
        let second = try Clip.text("second").export()
        let count = try #require(ClipboardIO.writeContents(first, replacing: nil, to: board).writtenCount)
        #expect(count == board.changeCount)
        let next = try #require(ClipboardIO.writeContents(second, replacing: count, to: board).writtenCount)
        #expect(next != count)
        #expect(ClipboardIO.writeContents(first, replacing: count, to: board).writtenCount == nil)
        #expect(board.string(forType: .string) == "second")
        #expect(ClipboardIO.writeContents(first, replacing: next, to: board).writtenCount != nil)
        #expect(board.string(forType: .string) == "first")
    }
}

extension ClipboardMediaTests {
    @MainActor @Test func restoringAnEmptyBoardRequiresTheExactOwnedCount() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("NotchClipboardTests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let owned = try #require(ClipboardIO.writeContents(Clip.text("test").export(), replacing: nil, to: board).writtenCount)
        #expect(ClipboardIO.writeContents([], replacing: nil, to: board).writtenCount == nil)
        let newer = try #require(ClipboardIO.writeContents(Clip.text("newer").export(), replacing: owned, to: board).writtenCount)
        #expect(ClipboardIO.writeContents([], replacing: owned, to: board).writtenCount == nil)
        #expect(board.string(forType: .string) == "newer")
        let restored = try #require(ClipboardIO.writeContents([], replacing: newer, to: board).writtenCount)
        #expect(restored == board.changeCount)
        #expect(board.pasteboardItems?.isEmpty == true)
    }
}
