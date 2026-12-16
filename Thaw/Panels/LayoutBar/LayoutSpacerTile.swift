//
//  LayoutSpacerTile.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Layout always draws the descriptor. A blank gap still needs a visible handle, even with capture off.
@MainActor
enum LayoutSpacerTile {
    static func size(for spacer: MenuBarSpacer) -> CGSize {
        CGSize(width: max(20, MenuBarSpacerManager.displayWidth(of: spacer)), height: 18)
    }

    static func image(for item: MenuBarItem, appState: AppState) -> NSImage? {
        guard let spacer = appState.spacerManager.spacer(for: item) ?? MenuBarSpacerIdentity.storedSpacer(for: item.tag) else { return nil }
        let image = MenuBarSpacerManager.spacerImage(for: spacer)
        let tint = LayoutBarItemView.menuBarForegroundColor(appState: appState)
        let contents = image.isTemplate ? image.tinted(with: tint) : image
        return NSImage(size: size(for: spacer), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            tint.withAlphaComponent(0.09).setFill()
            path.fill()
            tint.withAlphaComponent(0.45).setStroke()
            path.setLineDash([2, 2], count: 2, phase: 0)
            path.stroke()
            contents.draw(in: rect.centeredRect(forNaturalSize: contents.size))
            return true
        }
    }
}
