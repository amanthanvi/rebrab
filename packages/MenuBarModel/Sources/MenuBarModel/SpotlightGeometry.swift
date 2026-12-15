//
//  SpotlightGeometry.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// Where the spotlight outline goes for a menu bar item: the item's frame from the accessibility
/// tree, which has its origin at the top left of the main display, turned into the bottom-left
/// coordinates a window uses. Pure, so the placement is tested without a menu bar.
public enum SpotlightGeometry {
    /// How far the outline stands outside the item's own frame.
    public static let inset: CGFloat = 3

    /// The largest an item's frame is believed to be. A frame bigger than this is a reading error,
    /// and outlining it would box off the whole bar.
    public static let largestPlausibleWidth: CGFloat = 600
    public static let largestPlausibleHeight: CGFloat = 80

    /// How far a frame may reach outside a menu bar band and still count as inside it.
    public static let bandTolerance: CGFloat = 0.5

    /// The window frame for an item's AX frame, or nil when the frame can't be an item: empty, not finite, far bigger than
    /// a menu bar item, or not inside one of the displays' menu bar bands (a stranded item at x = -1, one pushed off the end
    /// of the bar, one that isn't drawn on any display).
    /// - Parameters:
    ///   - axFrame: the item's frame, origin at the top left of the primary display.
    ///   - primaryHeight: the primary display's height in points.
    ///   - menuBarBands: each display's menu bar, in the same coordinates as `axFrame`.
    public static func windowFrame(forAXFrame axFrame: CGRect, primaryHeight: CGFloat, menuBarBands: [CGRect]) -> CGRect? {
        guard isInsideAnyBand(axFrame, bands: menuBarBands) else { return nil }
        return windowFrame(forAXFrame: axFrame, primaryHeight: primaryHeight)
    }

    /// The window frame for an AX frame, without asking where the bars are.
    public static func windowFrame(forAXFrame axFrame: CGRect, primaryHeight: CGFloat) -> CGRect? {
        guard axFrame.origin.x.isFinite, axFrame.origin.y.isFinite, axFrame.width.isFinite, axFrame.height.isFinite,
              axFrame.width > 0, axFrame.height > 0,
              axFrame.width <= largestPlausibleWidth, axFrame.height <= largestPlausibleHeight,
              primaryHeight.isFinite, primaryHeight > 0
        else { return nil }
        let bottomLeftY = primaryHeight - axFrame.maxY
        return CGRect(x: axFrame.minX, y: bottomLeftY, width: axFrame.width, height: axFrame.height)
            .insetBy(dx: -inset, dy: -inset)
    }

    /// Whether the frame lies inside one menu bar band, give or take `bandTolerance`.
    public static func isInsideAnyBand(_ frame: CGRect, bands: [CGRect]) -> Bool {
        guard frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width.isFinite, frame.height.isFinite else { return false }
        return bands.contains { band in
            band.insetBy(dx: -bandTolerance, dy: -bandTolerance).contains(frame)
        }
    }

    /// The frame of the item with the identity, among the items drawn now. Nothing for an identity that isn't there (a
    /// concealed, overflowed or departed item), and never another item's frame: identities are unique where titles are not
    /// (two apps' "Item-0"). Identities are compared in canonical form, so an item whose title ticks (a clock, a meter) is
    /// still the item that was outlined.
    public static func frame(forIdentifier identifier: String, in items: [(identifier: String, frame: CGRect)]) -> CGRect? {
        guard !identifier.isEmpty else { return nil }
        let wanted = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        return items.first { MenuBarItemTag.canonicalPersistentIdentifier($0.identifier) == wanted }?.frame
    }

    /// The window frame to outline for the item, or nil: not drawn now, or its frame isn't on a display's menu bar.
    public static func outlineFrame(
        forIdentifier identifier: String,
        among drawn: [(identifier: String, frame: CGRect)],
        menuBarBands: [CGRect],
        primaryHeight: CGFloat
    ) -> CGRect? {
        guard let axFrame = frame(forIdentifier: identifier, in: drawn) else { return nil }
        return windowFrame(forAXFrame: axFrame, primaryHeight: primaryHeight, menuBarBands: menuBarBands)
    }
}
