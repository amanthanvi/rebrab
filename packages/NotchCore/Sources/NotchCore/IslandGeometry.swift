//
//  IslandGeometry.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// What the shell knows about one notched screen, in AppKit's global coordinates
/// (origin at the bottom left of the main screen).
public struct NotchScreenMetrics: Hashable, Sendable {
    public var screenFrame: CGRect
    /// The notch itself, from the screen's safe-area insets and auxiliary top areas.
    public var notch: CGRect

    public init(screenFrame: CGRect, notch: CGRect) {
        self.screenFrame = screenFrame
        self.notch = notch
    }
}

/// The Island's frames for each state. Pure, so they can be tested without a screen.
public enum IslandGeometry {
    /// How much room past the left ear the app's last menu must leave.
    public static let leftEarMargin: CGFloat = 8

    /// The tracking window's frame: the notch rect only, where no menu or menu bar item
    /// can sit, so hovering or clicking it never lands on anything else.
    public static func trackingFrame(_ metrics: NotchScreenMetrics) -> CGRect {
        metrics.notch
    }

    /// Compact: the notch plus the reserved right ear, and the left ear when it fits.
    public static func compactFrame(_ metrics: NotchScreenMetrics, earWidth: CGFloat, showsLeftEar: Bool) -> CGRect {
        let ear = max(0, earWidth)
        let minX = metrics.notch.minX - (showsLeftEar ? ear : 0)
        let maxX = metrics.notch.maxX + ear
        return CGRect(x: minX, y: metrics.notch.minY, width: maxX - minX, height: metrics.notch.height)
    }

    /// Expanded or banner: centred on the notch, hanging from the top of the screen,
    /// at least as wide as the notch, and kept on screen.
    public static func dropFrame(_ metrics: NotchScreenMetrics, contentSize: CGSize) -> CGRect {
        let width = min(max(contentSize.width, metrics.notch.width), metrics.screenFrame.width)
        let height = min(metrics.notch.height + max(0, contentSize.height), metrics.screenFrame.height)
        let minX = min(max(metrics.notch.midX - width / 2, metrics.screenFrame.minX), metrics.screenFrame.maxX - width)
        return CGRect(x: minX, y: metrics.screenFrame.maxY - height, width: width, height: height)
    }

    /// Whether the left ear may draw: only when the frontmost app's menus end left of
    /// it. An unknown menu frame never makes room, so long menus are never covered.
    public static func leftEarFits(applicationMenuFrame: CGRect?, metrics: NotchScreenMetrics, earWidth: CGFloat) -> Bool {
        guard let menus = applicationMenuFrame, !menus.isNull, earWidth > 0 else { return false }
        return menus.maxX + leftEarMargin <= metrics.notch.minX - earWidth
    }

    /// The right ear's reserved rect (MB-OVF-010): beside the notch on its right, as wide as
    /// the ear setting, whether or not anything draws there. Overflow keys off this rect, never
    /// off live activity, so an activity starting or ending never reflows the bar.
    public static func reservedRightEar(_ metrics: NotchScreenMetrics, earWidth: CGFloat) -> CGRect {
        CGRect(x: metrics.notch.maxX, y: metrics.notch.minY, width: max(0, earWidth), height: metrics.notch.height)
    }

    /// The room the drawn right ear keeps from the first status item.
    public static let rightEarClearance: CGFloat = 4

    /// The right ear as drawn: the reserved width, narrowed so it never covers the first status
    /// item right of the notch. Once overflow has moved the items out of the reserved rect this
    /// changes nothing; it guards the moments before, and a bar whose overflow Rebrab doesn't
    /// manage ("Move items that don't fit into Hidden" off), where nothing moves them.
    public static func drawnRightEarWidth(_ metrics: NotchScreenMetrics, earWidth: CGFloat, firstItemMinX: CGFloat?) -> CGFloat {
        let ear = max(0, earWidth)
        guard let firstItemMinX, firstItemMinX.isFinite, firstItemMinX >= metrics.notch.maxX else { return ear }
        return min(ear, max(0, firstItemMinX - rightEarClearance - metrics.notch.maxX))
    }

    // MARK: Floating Capsule

    /// The idle pill's width (NS-CAP-003: smaller while idle).
    public static let capsuleIdleWidth: CGFloat = 72
    /// How far the pill sits inside the bar's top and bottom edges.
    public static let capsuleInset: CGFloat = 3
    /// The empty bar the pill keeps on each side, from the last menu and the first item.
    public static let capsuleMargin: CGFloat = 8

    /// The bar's empty middle on a display without a notch: from the frontmost app's last menu
    /// to the first status item. An unknown menu frame leaves no room, so a pill never covers
    /// menus; with no status item the room runs to the screen's edge.
    ///
    /// `avoiding` is the Debug stand-in for a notchless display on a notched one: the room is
    /// then the wider stretch beside that rect, so the pill never hides under the notch.
    public static func capsuleRoom(
        menuMaxX: CGFloat?,
        firstItemMinX: CGFloat?,
        screenFrame: CGRect,
        avoiding notch: CGRect? = nil
    ) -> ClosedRange<CGFloat>? {
        guard let menuMaxX, menuMaxX.isFinite else { return nil }
        let lower = max(screenFrame.minX, menuMaxX)
        let upper = min(screenFrame.maxX, firstItemMinX.flatMap { $0.isFinite ? $0 : nil } ?? screenFrame.maxX)
        guard lower < upper else { return nil }
        guard let notch, notch.maxX > lower, notch.minX < upper else { return lower ... upper }
        let left = lower ... max(lower, min(upper, notch.minX))
        let right = min(upper, max(lower, notch.maxX)) ... upper
        return width(left) >= width(right) ? left : right
    }

    /// The idle pill, centred in the room, or nil when the room is narrower than the pill and
    /// its margins: then nothing is drawn collapsed.
    public static func capsulePill(room: ClosedRange<CGFloat>?, screenFrame: CGRect, barHeight: CGFloat) -> CGRect? {
        guard let room else { return nil }
        let height = barHeight - 2 * capsuleInset
        guard height > 0, width(room) - 2 * capsuleMargin >= capsuleIdleWidth else { return nil }
        let midX = (room.lowerBound + room.upperBound) / 2
        return CGRect(
            x: (midX - capsuleIdleWidth / 2).rounded(),
            y: screenFrame.maxY - capsuleInset - height,
            width: capsuleIdleWidth,
            height: height
        )
    }

    /// The compact pill: the idle one grown by an ear on each side, as far as the room allows.
    public static func capsuleCompact(pill: CGRect, room: ClosedRange<CGFloat>, earWidth: CGFloat) -> CGRect {
        let left = pill.minX - (room.lowerBound + capsuleMargin)
        let right = (room.upperBound - capsuleMargin) - pill.maxX
        let grow = max(0, min(max(0, earWidth), left, right))
        return pill.insetBy(dx: -grow, dy: 0)
    }

    private static func width(_ range: ClosedRange<CGFloat>) -> CGFloat {
        range.upperBound - range.lowerBound
    }

    /// Converts an AppKit global rect to Core Graphics' global space (origin at the top
    /// left of the main screen), which event taps use.
    public static func coreGraphicsRect(_ rect: CGRect, mainScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
