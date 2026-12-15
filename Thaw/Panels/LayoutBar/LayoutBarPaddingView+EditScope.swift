//
//  LayoutBarPaddingView+EditScope.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension LayoutBarPaddingView {
    /// The items a Layout bar drop moves, by canonical identifier: the dragged item, or a group handle's
    /// members. The drop runs carrying them (EditScope), so its physical moves and the applies it schedules may
    /// bring exactly these out of macOS's overflow. Each commit names the same items to
    /// OverflowOrderPolicy.commitPaneOrder (plus any it brought into the section), never a neighbour.
    static func draggedIdentifiers(_ sender: NSDraggingInfo) -> Set<String> {
        if let handle = sender.draggingSource as? LayoutBarGroupHandleView {
            return Set(handle.memberIdentifiers.map(MenuBarItemTag.canonicalPersistentIdentifier))
        }
        if let view = sender.draggingSource as? LayoutBarArrangedView, case let .item(item) = view.kind {
            return [MenuBarItemTag.canonicalPersistentIdentifier(item.uniqueIdentifier)]
        }
        return []
    }
}
