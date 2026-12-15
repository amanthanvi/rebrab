//
//  MenuBarArrangementMode.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

/// Who arranges the bar. Rebrab writes the order table and never drags an item itself (MENUBAR_CONTROL_BOUNDARY.md).
/// Automatic passes write only Rebrab's own keys, except drift correction, which restores the drifted Visible items'
/// recorded order (OrderWriteOrigin, MB-SEC-037). Manual keeps the user's ⌘-drag order: only an explicit Layout edit
/// writes an item's key.
nonisolated enum MenuBarArrangementMode: Int, CaseIterable, Identifiable {
    /// Layout drops, profiles, and saved order move real items.
    case automatic = 0
    /// Thaw never moves an item on its own. You arrange the bar with ⌘-drag or in Layout;
    /// Thaw records what it observes and moves only what a Layout edit asks for.
    case manual = 1

    var id: Int {
        rawValue
    }

    var localized: LocalizedStringResource {
        switch self {
        case .automatic: "Automatic"
        case .manual: "Manual"
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .automatic:
            "Rebrab keeps items in the order you set in Layout. If an item in Visible drifts out of that order without you moving it, Rebrab puts it back. Rebrab never drags items for you."
        case .manual:
            "You set the order yourself by ⌘-dragging items in the menu bar. Rebrab still hides and shows items, but only moves an item when you arrange it in Layout."
        }
    }

    /// Whether Thaw may move items and write preferred positions on its own in this mode.
    /// False still leaves explicit Layout edits; see ExplicitLayoutEdit.
    var permitsOrderEnforcement: Bool {
        self == .automatic
    }
}
