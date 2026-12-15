//
//  SearchPanelPlacement.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import SwiftUI

// MARK: - SearchPanelPlacement

/// Where Search opens. Raw values are stored, so never rename them.
nonisolated enum SearchPanelPlacement: String, CaseIterable, Identifiable {
    /// Across the middle of the display under the pointer, a little above centre.
    case centered
    /// With its search field under the pointer.
    case pointer
    /// Where it was last dragged, on that display; centred when that display isn't connected.
    case saved

    var id: String {
        rawValue
    }

    var localized: LocalizedStringKey {
        switch self {
        case .centered: "Centered"
        case .pointer: "At the pointer"
        case .saved: "Where you left it"
        }
    }

    /// The picker's note.
    var summary: LocalizedStringKey {
        switch self {
        case .centered: "Opens across the middle of the display under the pointer."
        case .pointer: "Opens with the search field under the pointer."
        case .saved: "Drag the panel to move it, and it opens there next time. On a display that isn't connected, it opens centered."
        }
    }
}

// MARK: - SearchPanelDisplay

/// A display as the placement math sees it, in AppKit's global coordinates (bottom-left origin).
nonisolated struct SearchPanelDisplay: Equatable {
    /// The display's UUID, which outlives its display ID across reconnections; nil when macOS gives none.
    var uuid: String?
    /// The whole display.
    var frame: CGRect
    /// The display less the menu bar and the Dock, where the panel's glass must stay.
    var visibleFrame: CGRect

    /// Whether the pointer is on this display. Like NSMouseInRect for an unflipped view, the bottom edge
    /// belongs to the display below and the top edge to this one, so a pointer at the very top of the
    /// screen is on the display it is at the top of.
    func containsPointer(_ point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x < frame.maxX && point.y > frame.minY && point.y <= frame.maxY
    }
}

// MARK: - SearchPanelSavedPosition

/// Where the panel was dragged to: its display and the glass's top-left corner, measured right and down from
/// that display's top-left corner, so it outlives the displays being rearranged.
nonisolated struct SearchPanelSavedPosition: Equatable {
    var displayUUID: String
    /// Right of the display's left edge.
    var x: CGFloat
    /// Down from the display's top edge.
    var y: CGFloat

    /// The stored dictionary; nil when anything is missing or isn't a finite number.
    init?(stored: [String: Any]) {
        guard
            let uuid = stored["display"] as? String, !uuid.isEmpty,
            let x = (stored["x"] as? NSNumber)?.doubleValue, x.isFinite,
            let y = (stored["y"] as? NSNumber)?.doubleValue, y.isFinite
        else {
            return nil
        }
        self.init(displayUUID: uuid, x: x, y: y)
    }

    init(displayUUID: String, x: CGFloat, y: CGFloat) {
        self.displayUUID = displayUUID
        self.x = x
        self.y = y
    }

    var stored: [String: Any] {
        ["display": displayUUID, "x": Double(x), "y": Double(y)]
    }

    /// The glass's top-left corner on display, in global coordinates, no higher than lets the window's top stay
    /// inside the visible frame. A position saved higher, before that cap, opens capped; what is stored stays as
    /// it was until the panel is dragged again.
    func glassTopLeft(on display: SearchPanelDisplay) -> CGPoint {
        CGPoint(
            x: display.frame.minX + x,
            y: min(display.frame.maxY - y, display.visibleFrame.maxY - SearchPanelGeometry.margin)
        )
    }
}

// MARK: - Placement math

nonisolated extension SearchPanelGeometry {
    /// Which of displays a showing opens on: the saved position's when the panel opens where it was left and
    /// that display is connected, else the one under the pointer, else nil (the caller falls back to the main
    /// display).
    static func openingDisplayIndex(
        placement: SearchPanelPlacement,
        pointer: CGPoint,
        saved: SearchPanelSavedPosition?,
        in displays: [SearchPanelDisplay]
    ) -> Int? {
        if placement == .saved, let saved, let index = displays.firstIndex(where: { $0.uuid == saved.displayUUID }) {
            return index
        }
        return displays.firstIndex { $0.containsPointer(pointer) }
    }

    /// The window's frame for this placement on display. Every placement keeps the open glass inside the
    /// display's visible frame and puts the window's top where it would be open, so the field stays put as the
    /// panel collapses. A saved position on another display (one no longer connected) opens centred.
    static func frame(
        isCollapsed: Bool,
        placement: SearchPanelPlacement,
        on display: SearchPanelDisplay,
        pointer: CGPoint,
        saved: SearchPanelSavedPosition?
    ) -> CGRect {
        switch placement {
        case .centered:
            return frame(isCollapsed: isCollapsed, in: display.visibleFrame)
        case .pointer:
            let content = contentSize(isCollapsed: false)
            let field = contentSize(isCollapsed: true).height
            let topLeft = CGPoint(x: pointer.x - content.width / 2, y: pointer.y + field / 2)
            return frame(isCollapsed: isCollapsed, glassTopLeft: topLeft, in: display.visibleFrame)
        case .saved:
            guard let saved, saved.displayUUID == display.uuid else {
                return frame(isCollapsed: isCollapsed, in: display.visibleFrame)
            }
            return frame(isCollapsed: isCollapsed, glassTopLeft: saved.glassTopLeft(on: display), in: display.visibleFrame)
        }
    }

    /// The window whose glass has its top-left corner at topLeft, moved the least so the open glass fits in
    /// visibleFrame. Glass wider than the space is centred across it; glass taller hangs from its top. The
    /// window's top, a margin above the glass, stays inside visibleFrame too: AppKit moves a window whose top is
    /// higher down when it is ordered front, and under Where you left it that move would be saved as a drag.
    static func frame(isCollapsed: Bool, glassTopLeft topLeft: CGPoint, in visibleFrame: CGRect) -> CGRect {
        let open = contentSize(isCollapsed: false)
        let x = open.width > visibleFrame.width
            ? visibleFrame.midX - open.width / 2
            : min(max(topLeft.x, visibleFrame.minX), visibleFrame.maxX - open.width)
        let highest = visibleFrame.maxY - margin
        let top = open.height > visibleFrame.height
            ? highest
            : min(max(topLeft.y, visibleFrame.minY + open.height), highest)
        let size = windowSize(isCollapsed: isCollapsed)
        return CGRect(
            x: (x - margin).rounded(),
            y: (top + margin - size.height).rounded(),
            width: size.width,
            height: size.height
        )
    }

    /// The window resized to the field alone or open, its top-left corner kept, so the field doesn't move.
    static func resized(_ frame: CGRect, isCollapsed: Bool) -> CGRect {
        let size = windowSize(isCollapsed: isCollapsed)
        return CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
    }

    /// The position to save for a window frame the user dragged on display; nil when the display has no UUID.
    static func savedPosition(for windowFrame: CGRect, on display: SearchPanelDisplay) -> SearchPanelSavedPosition? {
        guard let uuid = display.uuid else {
            return nil
        }
        return SearchPanelSavedPosition(
            displayUUID: uuid,
            x: windowFrame.minX + margin - display.frame.minX,
            y: display.frame.maxY - (windowFrame.maxY - margin)
        )
    }
}
