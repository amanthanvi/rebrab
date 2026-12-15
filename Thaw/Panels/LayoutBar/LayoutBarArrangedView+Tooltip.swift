//
//  LayoutBarArrangedView+Tooltip.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// A Layout bar's tooltips and the reveal lock (MB-SEC-056, 06#5).
extension LayoutBarArrangedView {
    /// Whether a tooltip on this view may show now: never off a Layout bar, nor for an item behind a lock for the bar's
    /// host, nor for a stand-in slot on a bar whose section is locked for it, or whose item is behind a lock now. A slot
    /// is made for an item assigned to its bar's section, but a bar an inspector holds keeps it after the item moves.
    var mayShowTooltip: Bool {
        guard let container = superview as? LayoutBarContainer, let gate = container.appState?.menuBarManager.revealGate else {
            return false
        }
        if case .opaqueSlot = kind, gate.isLocked(container.section, for: container.presentationID) { return false }
        return !container.screens(self)
    }
}

extension LayoutBarItemView {
    /// The tile's tooltip, which asks `mayShowTooltip` before it shows and works its text out then, so it stores none: a
    /// held bar keeps its tiles through a relock, and a folder icon's name leaves out a member that went behind the lock (06#5).
    static func tooltipController(for tile: LayoutBarItemView) -> CustomTooltipController {
        let controller = CustomTooltipController(text: "", view: tile)
        controller.canShow = { [weak tile] in tile?.mayShowTooltip ?? false }
        controller.textNow = { [weak tile] in tile?.tooltipText }
        return controller
    }
}
