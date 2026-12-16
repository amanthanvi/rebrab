//
//  MenuBarSpacer.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarModel
import ThawUI

// MARK: - MenuBarSpacer

/// One user-created spacer item.
nonisolated struct MenuBarSpacer: Codable, Identifiable, Equatable, Sendable {
    /// The narrowest useful spacer; anything below reads as a normal gap.
    static let minWidth: CGFloat = 8
    /// Wide enough to push items past a notch without being a footgun.
    static let maxWidth: CGFloat = 300
    /// A visible, obviously-intentional default gap.
    static let defaultWidth: CGFloat = 40

    let id: UUID
    var width: CGFloat
    /// Keep the immutable Core Graphics value across actors. ThawColor is the existing on-disk representation.
    private var fill: CGColor?
    var color: ThawColor? {
        get { fill.map { ThawColor(cgColor: $0) } }
        set { fill = newValue?.cgColor }
    }
    /// What it shows on the gap; nil, as in spacers saved before content existed, is a blank gap.
    var content: MenuBarSpacerContent?

    init(id: UUID = UUID(), width: CGFloat = Self.defaultWidth, color: ThawColor? = nil, content: MenuBarSpacerContent? = nil) {
        self.id = id
        self.width = width.clamped(to: Self.minWidth ... Self.maxWidth)
        fill = color?.cgColor
        self.content = content?.normalized
    }
}

nonisolated extension MenuBarSpacer {
    /// Bound the number of AppKit scenes a single imported profile can create.
    static let importLimit = 128

    var title: String { MenuBarSpacerIdentity.autosavePrefix + id.uuidString }
    var identifier: String { Self.identifier(for: id) }

    static func identifier(for id: UUID) -> String {
        "\(ThawMenuBarIdentity.bundleIdentifier):\(MenuBarSpacerIdentity.autosavePrefix)\(id.uuidString)"
    }

    static func validForImport(_ spacers: [MenuBarSpacer]) -> Bool {
        spacers.count <= importLimit && Set(spacers.map(\.id)).count == spacers.count && spacers.allSatisfy { spacer in
            guard (minWidth ... maxWidth).contains(spacer.width) else { return false }
            switch spacer.content {
            case let .text(text): return text.utf8.count <= 2048 && text.count <= MenuBarSpacerContent.maximumTextLength
            case let .symbol(symbol): return symbol.utf8.count <= 256
            case nil, .divider: return true
            }
        }
    }

    private enum CodingKeys: String, CodingKey { case id, width, color, content }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(width, forKey: .width)
        try values.encodeIfPresent(color, forKey: .color)
        try values.encodeIfPresent(content, forKey: .content)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: values.decode(UUID.self, forKey: .id),
            width: values.decode(CGFloat.self, forKey: .width),
            color: values.decodeIfPresent(ThawColor.self, forKey: .color),
            content: values.decodeIfPresent(MenuBarSpacerContent.self, forKey: .content)
        )
    }

    /// Layout must be able to move a spacer while it has no AppKit scene. Reuse the AX walk's stable window id.
    @MainActor
    var layoutItem: MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .thaw, title: title),
            windowID: MenuBarItemAXProvider.syntheticWindowID(namespace: .thaw, title: title, instanceIndex: 0),
            ownerPID: getpid(),
            sourcePID: getpid(),
            bounds: CGRect(x: -1, y: 0, width: MenuBarSpacerManager.displayWidth(of: self), height: 18),
            title: title,
            isOnScreen: false
        )
    }
}

extension MenuBarSpacerManager {
    /// The spacer's width on the bar: its own, or wider when its content needs it, never past the maximum.
    static func displayWidth(of spacer: MenuBarSpacer) -> CGFloat {
        min(max(spacer.width, spacer.content?.minimumWidth ?? 0), MenuBarSpacer.maxWidth)
    }

    /// macOS 27 requires a real image even for transparent gaps; contentless buttons are not composited. Content on
    /// no fill is a template, so the bar tints it as it does every other item; on a fill it takes black or white,
    /// whichever reads. Text with an emoji is no template, so the emoji keeps its colours; its other glyphs draw in the
    /// label colour, which resolves for the bar's appearance as the image is drawn.
    static func spacerImage(for spacer: MenuBarSpacer) -> NSImage {
        let fill = spacer.color.flatMap { NSColor(cgColor: $0.cgColor) }.flatMap { $0.alphaComponent > 0.01 ? $0 : nil }
        let content = spacer.content
        let keepsColors = content?.keepsColors ?? false
        let image = NSImage(size: NSSize(width: displayWidth(of: spacer), height: 18), flipped: false) { rect in
            if let fill {
                fill.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 2), xRadius: 4, yRadius: 4).fill()
            }
            content?.draw(in: rect, color: fill?.contrastingInk ?? (keepsColors ? .labelColor : .black))
            return true
        }
        image.isTemplate = fill == nil && content != nil && !keepsColors
        return image
    }
}
