//
//  LayoutBarPaddingView+DragSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension LayoutBarPaddingView {
    /// Whether a drag over this bar started in a bar of this bar's own selection model, as a tile or a group's handle
    /// (Q4=A, 06#4). A drag from another Layout view's bar, the Settings process or another app is refused before the
    /// bar freezes, so nothing freezes, slides or lands for it.
    func takesDrag(from source: Any?) -> Bool {
        switch source {
        case let tile as LayoutBarArrangedView: tile.dragSourceSelection === container.selection
        case let handle as LayoutBarGroupHandleView: handle.sourceContainer?.selection === container.selection
        default: false
        }
    }
}
