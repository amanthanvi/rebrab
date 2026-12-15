//
//  MenuBarSpacerContent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// What a spacer shows besides its gap (GRP-009): a divider line, text (an emoji is text) or an SF Symbol. A spacer
/// with none is a blank gap, as before.
nonisolated enum MenuBarSpacerContent: Codable, Equatable, Hashable, Sendable {
    case divider
    case text(String)
    case symbol(String)

    /// Longer text would crowd the bar; a spacer is a label, not a sentence.
    static let maximumTextLength = 24
    /// The space left each side of what a spacer shows.
    static let margin: CGFloat = 4

    /// The content as stored: text and a symbol name trimmed, text cut to `maximumTextLength` characters.
    var normalized: MenuBarSpacerContent {
        switch self {
        case .divider: .divider
        case let .text(text): .text(String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumTextLength)))
        case let .symbol(name): .symbol(name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

/// Measuring and drawing a spacer's content, in the menu bar's own font.
@MainActor
extension MenuBarSpacerContent {
    static let symbolPointSize: CGFloat = 13
    static let dividerHeight: CGFloat = 14

    /// The symbol image for name; nil when SF Symbols has none by that name.
    static func symbolImage(named name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .regular))
    }

    private func attributedText(_ text: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: color])
    }

    /// Whether it must keep its own colours: text with an emoji in it. A template takes the bar's ink, which would flatten
    /// an emoji to one colour; text without one, a symbol and the divider stay templates, so they follow the bar.
    nonisolated var keepsColors: Bool {
        guard case let .text(text) = self else { return false }
        return text.contains(where: \.isEmojiGlyph)
    }

    /// The narrowest spacer that shows it whole: its drawn width plus a margin each side; 0 for nothing to draw.
    var minimumWidth: CGFloat {
        let drawn: CGFloat = switch self {
        case .divider: 1
        case let .text(text): text.isEmpty ? 0 : ceil(attributedText(text, color: .black).size().width)
        case let .symbol(name): Self.symbolImage(named: name).map { ceil($0.size.width) } ?? 0
        }
        return drawn > 0 ? drawn + 2 * Self.margin : 0
    }

    /// Draws it centred in rect, in color.
    func draw(in rect: CGRect, color: NSColor) {
        switch self {
        case .divider:
            color.setFill()
            let height = min(Self.dividerHeight, rect.height)
            NSBezierPath(rect: CGRect(x: rect.midX - 0.5, y: rect.midY - height / 2, width: 1, height: height)).fill()
        case let .text(text):
            let string = attributedText(text, color: color)
            let size = string.size()
            string.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        case let .symbol(name):
            guard let image = Self.symbolImage(named: name)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
            else { return }
            let size = image.size
            image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
        }
    }
}

extension NSColor {
    /// Black or white, whichever reads better on this colour.
    var contrastingInk: NSColor {
        guard let srgb = usingColorSpace(.sRGB) else { return .black }
        let luminance = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
        return luminance > 0.55 ? .black : .white
    }
}
