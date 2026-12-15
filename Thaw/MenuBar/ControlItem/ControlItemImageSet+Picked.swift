//
//  ControlItemImageSet+Picked.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Rebrab's icon picked as an SF Symbol or an emoji (MB-SEC-012). Both are custom icons in the stored form a picked
/// image file already uses, so nothing new is persisted: a symbol is `.symbol(name)`, drawn as a template in the menu
/// bar's own color; an emoji is drawn once into PNG data, `.data`, and keeps its colors.
nonisolated extension ControlItemImageSet {
    /// The symbols the picker offers: public SF Symbols legible at menu bar size.
    static let pickerSymbols = [
        "star.fill", "heart.fill", "bolt.fill", "flame.fill", "leaf.fill", "drop.fill",
        "moon.fill", "sun.max.fill", "cloud.fill", "snowflake", "sparkles", "circle.hexagongrid.fill",
        "square.grid.2x2.fill", "circle.grid.3x3.fill", "rectangle.stack.fill", "tray.fill", "archivebox.fill", "shippingbox.fill",
        "eye.slash.fill", "eye.fill", "lock.fill", "key.fill", "bell.fill", "flag.fill",
        "tag.fill", "bookmark.fill", "gearshape.fill", "hammer.fill", "paintbrush.fill", "wand.and.stars",
        "music.note", "gamecontroller.fill", "cup.and.saucer.fill", "pawprint.fill", "hare.fill", "tortoise.fill",
        "ant.fill", "ladybug.fill", "fish.fill", "bird.fill", "atom", "circle.fill",
    ]

    /// A custom icon of the system symbol with this name, or nil when macOS has no such symbol.
    @MainActor
    static func pickedSymbol(_ name: String) -> ControlItemImageSet? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil else { return nil }
        return ControlItemImageSet(name: .custom, image: .symbol(trimmed))
    }

    /// A custom icon of the first emoji in text, drawn into PNG data; nil when text has none.
    @MainActor
    static func pickedEmoji(_ text: String) -> ControlItemImageSet? {
        guard let emoji = text.first(where: \.isEmojiGlyph), let data = emojiPNG(emoji) else { return nil }
        return ControlItemImageSet(name: .custom, image: .data(data))
    }

    /// The emoji drawn large on a clear background into PNG data, to be brought down to the bar like any picked image
    /// (ControlItemImage.scaledToFitMenuBar).
    @MainActor
    static func emojiPNG(_ emoji: Character, pointSize: CGFloat = 64) -> Data? {
        let string = NSAttributedString(string: String(emoji), attributes: [.font: NSFont.systemFont(ofSize: pointSize)])
        let size = string.size()
        let width = Int(ceil(size.width)), height = Int(ceil(size.height))
        guard width > 0, height > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: width,
                  pixelsHigh: height,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ),
              let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        string.draw(at: .zero)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// Whether this custom icon is a picked image (a file or an emoji), the only kind the template switch changes. A
    /// symbol is always drawn in the bar's own color.
    var isPickedImage: Bool {
        guard case .custom = name, case .data = hidden else { return false }
        return true
    }
}
