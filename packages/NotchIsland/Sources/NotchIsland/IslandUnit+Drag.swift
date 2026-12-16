//
//  IslandUnit+Drag.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// Drags over the Island, and what counts as over it: the drawn pieces and any child window a
/// module attaches to the panel (NS-SHELF-002).
extension IslandUnit {
    /// Re-reads whether a running module accepts drops; the Island takes drags only then.
    func refreshDrops() {
        let accepts = controller.acceptsDrops()
        tracking.acceptsDrags = accepts
        panel?.acceptsDrags = accepts
        if !accepts, machine.isDragging {
            handle(.dragExited)
        }
    }

    /// A drag opens the tray only for a module that takes drops, and keeps it open while it
    /// is over the Island. Returns whether the tray is open for it.
    func drag(_ drag: IslandDrag) -> Bool {
        switch drag {
        case .entered:
            guard controller.acceptsDrops() else { return false }
            handle(.dragEntered)
            // A tray already open shows the page that takes the drop, too (NS-SHELF-002).
            if machine.isOpen, let page = controller.content.dropPage(), model.pages.contains(where: { $0.id == page }) {
                model.selectedPage = page
            }
            return machine.isOpen
        case .exited, .ended:
            // Only a drag the tray opened for has anything to end; moving on to a module's drop
            // target inside the panel doesn't end it.
            // Over what the Island draws (the tracking rect, the neck, the body), not its bounding
            // frame, whose cutouts beside the neck belong to the menu bar.
            let insidePanel = isOverDrawnIsland(controller.pointerLocation())
            if machine.isDragging, IslandDragRules.endsDrag(drag, pointerInsidePanel: insidePanel) {
                handle(.dragExited)
                // A drop with the pointer resting on the tray: the drag's end counted as the
                // pointer leaving, so it comes back, and the tray stays while the pointer does.
                if drag == .ended, insidePanel {
                    handle(.pointerEntered)
                }
            }
            return false
        }
    }

    /// Whether a point is over what this Island draws in its applied state: the tracking rect
    /// (as `contains` counts it), the neck through the bar, the body below it, the left ear, or a
    /// child window. Read from the applied state's pieces, not the animating shape, nor the
    /// panel's bounding frame.
    func isOverDrawnIsland(_ location: CGPoint) -> Bool {
        if tracking.isVisible || !screen.isCapsule, Self.withTopSlack(tracking.frame).contains(location) {
            return true
        }
        if visibleChildWindows.contains(where: { $0.frame.contains(location) }) {
            return true
        }
        return drawnRects.contains { Self.withTopSlack($0).contains(location) }
    }

    /// A rect with one point of slack at its top only, the screen's edge, where the pointer stops;
    /// a point just below the tray's body is outside it.
    private static func withTopSlack(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 1)
    }

    /// The rects the applied state draws in the panel: its pieces and the left ear.
    var drawnRects: [CGRect] {
        guard appliedState.drawsPanel else { return [] }
        return pieces(body: appliedBody, neck: appliedNeck) + [leftEarRect].compactMap(\.self)
    }

    /// Whether a module's child window, such as a share popover, is up over the tray; it keeps
    /// the tray open, as the pointer over it does.
    var hasVisibleChildWindow: Bool {
        !visibleChildWindows.isEmpty
    }

    /// The panel's visible child windows, in the order they were attached.
    var visibleChildWindows: [NSWindow] {
        panel?.childWindows?.filter(\.isVisible) ?? []
    }
}
