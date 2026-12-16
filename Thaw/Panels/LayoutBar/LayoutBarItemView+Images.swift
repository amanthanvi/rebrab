//
//  LayoutBarItemView+Images.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Layout and the Rebrab Bar use the same owner lookup. A Layout badge occupies its own
/// space beside a real capture. A fallback app icon never gets a second copy of itself.
@MainActor
struct LayoutCaptureBadge {
    private let image: NSImage?

    init(item: MenuBarItem, capture: MenuBarItemGlyphCapture?, appState: AppState?) {
        if let appState, appState.settings.layout.showAppIconsInLayout,
           !appState.settings.layout.alwaysUseAppIconForMenuBarItems,
           !MenuBarItemIconChoices.shared.hasChoice(for: item),
           OverflowFallbackIcon.isUsableCapture(capture, for: item)
        {
            image = ThawBarAppIconBadge.icon(for: item)
        } else {
            image = nil
        }
    }

    var width: CGFloat {
        image == nil ? 0 : ThawBarAppIconBadge.side + ThawBarAppIconBadge.spacing
    }

    /// Draws the badge and returns the remaining rectangle for the full-sized capture.
    func draw(in bounds: CGRect, fraction: CGFloat) -> CGRect {
        guard let image, bounds.width > width else { return bounds }
        let side = ThawBarAppIconBadge.side
        let frame = CGRect(x: bounds.minX, y: bounds.midY - side / 2, width: side, height: side)
        image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: fraction)
        return bounds.divided(atDistance: width, from: .minXEdge).remainder
    }
}

extension LayoutBarItemView {
    /// Capture, fallback and system-padding rules shared with the Bar preview.
    /// The preview supplies its own badge according to the Bar's separate setting.
    static func renderedTile(
        for item: MenuBarItem,
        in section: MenuBarSection.Name,
        appState: AppState,
        includesLayoutBadge: Bool = true
    ) -> NSImage {
        if let image = LayoutSpacerTile.image(for: item, appState: appState) { return image }
        let capture = appState.imageCache.image(for: item.tag)
        let useFallback = prefersFallback(for: item, in: section, appState: appState, capture: capture)
        let tileCapture = useFallback ? nil : capture
        let badge = LayoutCaptureBadge(item: item, capture: tileCapture, appState: includesLayoutBadge ? appState : nil)
        let padding = systemItemHorizontalPadding(
            for: item,
            image: tileCapture,
            desiredPadding: Metrics.defaultSystemItemHorizontalPadding + CGFloat(appState.spacingManager.offset)
        )
        let size = preferredSize(for: item, image: tileCapture, additionalHorizontalPadding: padding + badge.width)
        let scale = tileCapture?.scale ?? NSScreen.main?.backingScaleFactor ?? 2
        return tileBitmap(size: size, scale: scale) { bounds in
            if let tileCapture {
                let image = NSImage(cgImage: tileCapture.cgImage, size: tileCapture.pointSize)
                let rect = badge.draw(in: bounds, fraction: 1)
                image.draw(in: rect.centeredRect(forNaturalSize: image.size), from: .zero, operation: .sourceOver, fraction: 1)
            } else if let fallback = OverflowFallbackIcon.preferredImage(for: item, appState: appState) {
                let rect = overflowFallbackDrawRect(for: item, imageSize: fallback.size, bounds: bounds, isChosenIcon: MenuBarItemIconChoices.shared.hasChoice(for: item))
                let drawn = fallback.isTemplate ? fallback.tinted(with: menuBarForegroundColor(appState: appState)) : fallback
                drawn.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            }
        }
    }

    /// Render at the source scale so a drag and a preview keep every captured pixel.
    static func tileBitmap(size: CGSize, scale: CGFloat, draw: (CGRect) -> Void) -> NSImage {
        let tile = NSImage(size: size)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int((size.width * scale).rounded(.up)),
            pixelsHigh: Int((size.height * scale).rounded(.up)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return tile }
        // Context creation reads the point size to derive the backing scale.
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return tile }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        draw(CGRect(origin: .zero, size: size))
        tile.addRepresentation(rep)
        return tile
    }
}
