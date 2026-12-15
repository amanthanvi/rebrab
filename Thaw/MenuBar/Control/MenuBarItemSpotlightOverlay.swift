//
//  MenuBarItemSpotlightOverlay.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// What puts an outline on the screen, so a test can stand in for the window.
@MainActor
protocol SpotlightOutlining: AnyObject {
    func show(frame: CGRect)
    func hide()
}

/// Rebrab's own window that outlines a real menu bar item: a rounded outline in the accent colour over the item's frame. It is
/// the menu bar overlay panel the rest of Rebrab uses (nonactivating, borderless, click-through, hidden from captures so the
/// ring is never baked into an item's cached picture) and is registered as an overlay while it is up, so rehide doesn't take it
/// for an open menu. It uses no private API. The panel is made at each show and released at hide, so the accent colour and
/// Reduce Motion are read each time and nothing lingers when no outline is up.
@MainActor
final class MenuBarItemSpotlightOverlay: SpotlightOutlining {
    private var panel: NSPanel?

    var isShowing: Bool {
        panel?.isVisible == true
    }

    /// Outlines the window frame (bottom-left coordinates), moving the outline when one is already up.
    func show(frame: CGRect) {
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.setFrame(frame, display: false)
        if !panel.isVisible {
            panel.orderFrontRegardless()
            panel.registerAsMenuBarOverlay()
        }
    }

    func hide() {
        guard let panel else { return }
        panel.unregisterAsMenuBarOverlay()
        panel.contentView?.layer?.removeAllAnimations()
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel.menuBarOverlay(opaque: false, absorbsClicks: false)
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityElement(false)
        let content = NSView()
        content.wantsLayer = true
        if let layer = content.layer {
            layer.cornerRadius = 8
            layer.borderWidth = 2
            layer.borderColor = NSColor.controlAccentColor.cgColor
            layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
            layer.shadowColor = NSColor.controlAccentColor.cgColor
            layer.shadowOpacity = 0.8
            layer.shadowRadius = 4
            layer.shadowOffset = .zero
            // A slow pulse says "this one", and is left out for people who asked for less motion.
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1.0
                pulse.toValue = 0.6
                pulse.duration = 0.8
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                layer.add(pulse, forKey: "pulse")
            }
        }
        panel.contentView = content
        return panel
    }
}
