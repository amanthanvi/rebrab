//
//  LayoutBarPaddingView+LayoutHold.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension LayoutBarPaddingView {
    /// #474: while the saved layout is held, an item's or a group handle's drop is refused before it seats, writes, notes
    /// a first hide or registers an undo. The tile goes back where it was, the bars take updates again and Layout's line
    /// says why. The New Items badge's drop moves no item, so it still lands.
    func refusesDropWhileLayoutHeld(_ sender: NSDraggingInfo) -> Bool {
        let handle = sender.draggingSource as? LayoutBarGroupHandleView
        let view = sender.draggingSource as? LayoutBarArrangedView
        guard handle != nil || view?.isNewItemsBadge == false, LayoutHeldRefusal.refuses(container.appState) else { return false }
        if let handle {
            restoreAfterGroupDrop(handle)
        } else if let view {
            let source = view.oldContainerInfo?.container
            container.handleDrag(sender, phase: .exited)
            view.hasContainer = false
            finishDrag(view, sourceContainer: source)
        }
        return true
    }
}
