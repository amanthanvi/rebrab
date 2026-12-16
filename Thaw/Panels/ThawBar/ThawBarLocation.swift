//
//  ThawBarLocation.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI

/// Locations where the Thaw Bar can appear.
/// Raw values and case names are stored and used by rebrab:// links, so only the labels may change.
nonisolated enum ThawBarLocation: Int, CaseIterable, Codable, Identifiable {
    /// Under the pointer when it is on an empty part of the menu bar as the bar opens,
    /// otherwise under the Thaw icon.
    case dynamic = 0

    /// The Thaw Bar will appear centered below the mouse pointer.
    case mousePointer = 1

    /// The Thaw Bar will appear centered below the Thaw icon.
    case thawIcon = 2

    /// The Thaw Bar will appear aligned to the left edge of the display.
    case leftAligned = 3

    /// The Thaw Bar will appear aligned to the right edge of the display.
    case rightAligned = 4

    /// Centered below the menu bar on the requested display.
    case centered = 5

    var id: Int {
        rawValue
    }

    var localized: LocalizedStringKey {
        switch self {
        case .dynamic: "Pointer or \(Constants.displayName) icon"
        case .mousePointer: "Under the pointer"
        case .thawIcon: "Under the \(Constants.displayName) icon"
        case .leftAligned: "Left edge"
        case .rightAligned: "Right edge"
        case .centered: "Center of display"
        }
    }

    /// Unclamped horizontal placement. Read the live icon only for an icon anchor.
    func originX(on display: CGRect, width: CGFloat, pointer: CGPoint?, iconX: () -> CGFloat?) -> CGFloat? {
        switch self {
        case .dynamic: nil
        case .mousePointer: pointer.map { $0.x - width / 2 }
        case .thawIcon: iconX().map { $0 - width / 2 }
        case .leftAligned: display.minX + 24
        case .rightAligned: display.maxX - width - 24
        case .centered: display.midX - width / 2
        }
    }

    /// Accepts exact case names or raw integer values.
    static func fromString(_ value: String) -> ThawBarLocation? {
        switch value {
        case "dynamic", "0":
            return .dynamic
        case "mousePointer", "1":
            return .mousePointer
        // "iceIcon" is the Ice-era spelling, kept for script compatibility.
        case "thawIcon", "iceIcon", "2":
            return .thawIcon
        case "leftAligned", "3":
            return .leftAligned
        case "rightAligned", "4":
            return .rightAligned
        case "centered", "5":
            return .centered
        default:
            return nil
        }
    }
}

/// Where a shortcut opens the Thaw Bar. Stored as the thawBarLocationOnHotkey switch,
/// which profiles and rebrab:// links also read, so both values keep their meaning.
nonisolated enum ThawBarShortcutPlacement: CaseIterable, Hashable, Identifiable {
    /// The shortcut opens the bar where the display's Location says.
    case location
    /// The shortcut opens the bar centered on the pointer, wherever it is on the screen.
    case pointer

    init(opensAtPointer: Bool) {
        self = opensAtPointer ? .pointer : .location
    }

    var opensAtPointer: Bool {
        self == .pointer
    }

    var id: Self {
        self
    }

    var localized: LocalizedStringKey {
        switch self {
        case .location: "Use Location"
        case .pointer: "Centered on the pointer"
        }
    }
}

extension ThawBarPanel {
    /// macOS reports status items on one bar even when their mirrors were clicked
    /// on another. Ignore parked icons and stale frames left by a disconnected display.
    static nonisolated func iconAnchor(_ frame: CGRect, on display: CGRect, displays: [CGRect]) -> CGRect? {
        guard displays.contains(display),
              let source = MenuBarItemGeometry.barScreen(holding: frame, among: displays)
        else { return nil }
        let anchor = MirroredBarGeometry.rebasedFrame(frame, from: source, to: display)
        return isUsableThawIconAnchor(anchor, screenFrame: display) ? anchor : nil
    }

    /// Nil when placement resolves to an icon that is switched off, sending callers to the right edge.
    /// Its movable 2-point stand-in would make the bar jump between opens.
    static nonisolated func concreteLocation(
        for location: ThawBarLocation,
        pointerInEmptyMenuBarSpace: Bool,
        hasPointerLocation: Bool,
        showsThawIcon: Bool
    ) -> ThawBarLocation? {
        var resolved = location
        if resolved == .dynamic {
            resolved = pointerInEmptyMenuBarSpace ? .mousePointer : .thawIcon
        }
        if resolved == .mousePointer, !hasPointerLocation {
            resolved = .thawIcon
        }
        if resolved == .thawIcon, !showsThawIcon {
            return nil
        }
        return resolved
    }
}
