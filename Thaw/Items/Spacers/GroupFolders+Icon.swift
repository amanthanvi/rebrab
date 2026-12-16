//
//  GroupFolders+Icon.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// What a folder icon draws (GRP-003): the picture, else the text, else the symbol.
enum GroupFolderIcon: Equatable {
    case symbol(String)
    case text(String)
    case image(URL)
}

extension GroupFolders.Style {
    /// The picture when its name resolves inside directory, else the text, else the symbol. A name that doesn't
    /// resolve (missing, not Rebrab's own, or outside the folder) falls back as if there were none.
    func icon(in directory: URL = GroupFolderIcons.directory) -> GroupFolderIcon {
        if let imageName, let url = GroupFolderIcons.fileURL(forName: imageName, in: directory) {
            return .image(url)
        }
        if let text {
            return .text(text)
        }
        return .symbol(symbol)
    }

    /// Text short enough for one menu bar icon: another app's or the person's text, cleaned as display text is
    /// (ItemSiblingLabels.cleaned), then cut to 2 characters of emoji or 3 of anything else. Nil when nothing is left.
    static func folderText(_ raw: String) -> String? {
        guard let cleaned = ItemSiblingLabels.cleaned(raw, keepingEmojiJoins: true) else { return nil }
        let limit = cleaned.allSatisfy(\.isEmojiGlyph) ? 2 : 3
        return String(cleaned.prefix(limit))
    }

    /// A saved style. Keys a build doesn't know, and values it can't use, are ignored here and kept in the store
    /// (FolderStyleEntries); a style saved before text and pictures decodes as it was.
    static func decoded(from entry: [String: Any]) -> Self {
        Self(
            symbol: entry["symbol"] as? String ?? defaultSymbol,
            color: (entry["color"] as? String).flatMap(NSColor.init(hexString:)),
            text: (entry["text"] as? String).flatMap(folderText),
            imageName: (entry["image"] as? String).flatMap { GroupFolderIcons.isOwnName($0) ? $0 : nil }
        )
    }

    /// The saved form: the symbol always, and the color, text and picture name when set.
    var encoded: [String: String] {
        var entry = ["symbol": symbol]
        entry["color"] = color?.hexString
        entry["text"] = text
        entry["image"] = imageName
        return entry
    }
}

extension GroupFolders {
    /// The folder icon's image for style (GRP-003): its picture, its text or emoji, or its symbol, in the style's
    /// color when it has one and as a template in the menu bar's own color otherwise. Emoji keep their own colors.
    static func iconImage(for style: Style, in directory: URL = GroupFolderIcons.directory) -> NSImage? {
        switch style.icon(in: directory) {
        case let .image(url):
            guard let image = GroupFolderIcons.image(named: url.lastPathComponent, in: directory) else {
                var fallback = style
                fallback.imageName = nil
                return iconImage(for: fallback, in: directory)
            }
            image.isTemplate = false
            return image
        case let .text(text):
            return textImage(text, color: style.color)
        case let .symbol(name):
            var image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: Style.defaultSymbol, accessibilityDescription: nil)
            if let color = style.color {
                image = image?.withSymbolConfiguration(.init(paletteColors: [color]))
                image?.isTemplate = false
            } else {
                image?.isTemplate = true
            }
            return image
        }
    }

    /// text drawn in the menu bar's font, as one icon, labelled with the text for VoiceOver.
    static func textImage(_ text: String, color: NSColor?) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuBarFont(ofSize: 0),
            .foregroundColor: color ?? NSColor.black,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = CGSize(width: max(ceil(string.size().width), 1), height: max(ceil(string.size().height), 1))
        let image = NSImage(size: size, flipped: false) { rect in
            string.draw(in: rect)
            return true
        }
        // A template is drawn in the bar's own ink, which would flatten an emoji's colors.
        image.isTemplate = color == nil && !text.contains(where: \.isEmojiGlyph)
        image.accessibilityDescription = text
        return image
    }
}

nonisolated extension Character {
    /// Whether this character draws as an emoji picture, not as text.
    var isEmojiGlyph: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}

extension NSColor {
    /// #RRGGBB in sRGB, for storing a color in defaults.
    var hexString: String? {
        guard let rgb = usingColorSpace(.sRGB) else { return nil }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            .map { Int(($0 * 255).rounded()).clamped(to: 0 ... 255) }
        return String(format: "#%02X%02X%02X", components[0], components[1], components[2])
    }

    convenience init?(hexString: String) {
        let hex = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
