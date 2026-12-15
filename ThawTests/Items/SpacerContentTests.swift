//
//  SpacerContentTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw
import ThawUI

/// A spacer shows a line, text or an emoji, or an SF Symbol (GRP-009), and spacers saved before stay blank gaps.
@MainActor
@Suite("Spacer content", .serialized)
struct SpacerContentTests {
    @Test("A spacer saved before content existed decodes as a blank gap")
    func oldSpacersStayBlank() throws {
        let id = UUID()
        let old = Data(#"[{"id":"\#(id.uuidString)","width":24}]"#.utf8)
        let decoded = try JSONDecoder().decode([MenuBarSpacer].self, from: old)
        #expect(decoded.first?.id == id)
        #expect(decoded.first?.content == nil)
        #expect(decoded.first?.width == 24)
    }

    @Test("Every kind of content round-trips", arguments: [
        MenuBarSpacerContent.divider, .text("Work 🧰"), .symbol("star.fill"),
    ])
    func contentRoundTrips(content: MenuBarSpacerContent) throws {
        let spacer = MenuBarSpacer(width: 24, content: content)
        let decoded = try JSONDecoder().decode([MenuBarSpacer].self, from: JSONEncoder().encode([spacer]))
        #expect(decoded == [spacer])
    }

    @Test("Text and symbol names are trimmed, and text is kept to a label's length")
    func normalized() {
        #expect(MenuBarSpacer(content: .text("  Mail  ")).content == .text("Mail"))
        #expect(MenuBarSpacer(content: .symbol(" star ")).content == .symbol("star"))
        let long = String(repeating: "x", count: 60)
        #expect(MenuBarSpacer(content: .text(long)).content == .text(String(repeating: "x", count: MenuBarSpacerContent.maximumTextLength)))
    }

    @Test("A spacer widens to show its content whole, and never past the maximum")
    func widensToFit() {
        let narrow = MenuBarSpacer(width: MenuBarSpacer.minWidth, content: .text("Projects"))
        let width = MenuBarSpacerManager.displayWidth(of: narrow)
        #expect(width > MenuBarSpacer.minWidth)
        #expect(width == MenuBarSpacerContent.text("Projects").minimumWidth)
        #expect(MenuBarSpacerManager.displayWidth(of: MenuBarSpacer(width: 120, content: .divider)) == 120, "a wide spacer keeps its width")
        #expect(MenuBarSpacerManager.displayWidth(of: MenuBarSpacer(width: 40)) == 40)
        #expect(MenuBarSpacerContent.symbol("no.such.symbol.anywhere").minimumWidth == 0)
        #expect(MenuBarSpacerContent.text("").minimumWidth == 0)
        #expect(MenuBarSpacerManager.displayWidth(of: MenuBarSpacer(width: 8, content: .text(String(repeating: "W", count: 24)))) <= MenuBarSpacer.maxWidth)
    }

    @Test("Content draws on the gap: a template on no fill, black or white on a fill; a blank gap draws nothing", arguments: [
        MenuBarSpacerContent.divider, .text("Hi"), .symbol("star.fill"),
    ])
    func draws(content: MenuBarSpacerContent) throws {
        let blank = MenuBarSpacerManager.spacerImage(for: MenuBarSpacer(width: 40))
        #expect(!blank.isTemplate)
        #expect(try Self.inkedPixels(blank) == 0)
        let shown = MenuBarSpacerManager.spacerImage(for: MenuBarSpacer(width: 40, content: content))
        #expect(shown.isTemplate, "the bar tints it like any item")
        #expect(try Self.inkedPixels(shown) > 0)
        let onFill = MenuBarSpacerManager.spacerImage(for: MenuBarSpacer(width: 40, color: ThawColor(cgColor: NSColor.systemBlue.cgColor), content: content))
        #expect(!onFill.isTemplate)
    }

    @Test("An emoji keeps its colours: text with one is no template; plain text and a symbol stay templates")
    func emojiKeepsColors() throws {
        let emoji = MenuBarSpacerManager.spacerImage(for: MenuBarSpacer(width: 8, content: .text("⭐")))
        #expect(!emoji.isTemplate, "a template would draw it in the bar's one ink")
        #expect(try Self.colouredPixels(emoji) > 0)
        #expect(!MenuBarSpacerManager.spacerImage(for: MenuBarSpacer(width: 8, content: .text("Aa ⭐"))).isTemplate)
        #expect(MenuBarSpacerManager.spacerImage(for: MenuBarSpacer(width: 8, content: .text("Aa"))).isTemplate)
        #expect(MenuBarSpacerManager.spacerImage(for: MenuBarSpacer(width: 8, content: .symbol("star"))).isTemplate)
        #expect(MenuBarSpacerContent.text("🙂").keepsColors && !MenuBarSpacerContent.text("Aa").keepsColors)
        #expect(!MenuBarSpacerContent.symbol("star").keepsColors && !MenuBarSpacerContent.divider.keepsColors)
    }

    @Test("Ink on a fill is whichever of black and white reads")
    func ink() {
        #expect(NSColor.white.contrastingInk == .black)
        #expect(NSColor.black.contrastingInk == .white)
        #expect(NSColor(srgbRed: 0, green: 0, blue: 0.6, alpha: 1).contrastingInk == .white)
    }

    @Test("The picker keeps what a spacer shows when its kind is picked again, and starts each kind fresh")
    func pickerKinds() {
        #expect(LayoutSpacerContentKind(.text("A")) == .text)
        #expect(LayoutSpacerContentKind.text.content(keeping: .text("A")) == .text("A"))
        #expect(LayoutSpacerContentKind.symbol.content(keeping: .text("A")) == .symbol("star"))
        #expect(LayoutSpacerContentKind.blank.content(keeping: .divider) == nil)
        #expect(LayoutSpacerContentKind(nil) == .blank)
    }

    @Test("Changing what a spacer shows is one undo step, which puts the old content back", .scratchDefaults)
    func contentUndo() throws {
        let spacers = MenuBarSpacerManager()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        spacers.addSpacer()
        let spacer = try #require(spacers.spacers.last)
        defer { spacers.removeSpacer(id: spacer.id) }
        undoManager.beginUndoGrouping()
        spacers.setContent(.text("Mail"), for: spacer.id, undoManager: undoManager)
        undoManager.endUndoGrouping()
        #expect(spacers.spacers.last?.content == .text("Mail"))
        #expect(undoManager.undoActionName == MenuBarSpacerManager.contentActionName)
        undoManager.undo()
        #expect(spacers.spacers.last?.content == nil)
        undoManager.redo()
        #expect(spacers.spacers.last?.content == .text("Mail"))
    }

    /// The pixels the image draws with any alpha, in a bitmap of its own size.
    /// Pixels drawn in a colour, not a grey: an emoji's.
    private static func colouredPixels(_ image: NSImage) throws -> Int {
        let width = Int(image.size.width), height = Int(image.size.height)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        var count = 0
        for x in 0 ..< width {
            for y in 0 ..< height {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
                if max(c.redComponent, c.greenComponent, c.blueComponent) - min(c.redComponent, c.greenComponent, c.blueComponent) > 0.2 {
                    count += 1
                }
            }
        }
        return count
    }

    private static func inkedPixels(_ image: NSImage) throws -> Int {
        let width = Int(image.size.width), height = Int(image.size.height)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        var count = 0
        for x in 0 ..< width {
            for y in 0 ..< height where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 {
                count += 1
            }
        }
        return count
    }
}
