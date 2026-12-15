//
//  LayoutBarPaddingView+SpacerDrop.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension LayoutBarPaddingView {
    /// Posts the reason on entry, since a refused destination may never receive a drop.
    func refusesSpacerDrag(_ sender: NSDraggingInfo) -> Bool {
        guard container.section != .visible, let appState = container.appState else { return false }
        let items: [MenuBarItem]
        if let handle = sender.draggingSource as? LayoutBarGroupHandleView {
            let members = Set(handle.memberIdentifiers)
            items = appState.itemManager.managedItems(for: handle.sourceSection).filter { members.contains($0.uniqueIdentifier) }
        } else if let source = sender.draggingSource as? LayoutBarArrangedView {
            let sourceBar = source.oldContainerInfo?.container ?? container
            items = sourceBar.dragUnitViews(for: source).compactMap {
                if case let .item(item) = $0.kind { item } else { nil }
            }
        } else {
            return false
        }
        guard let refusal = LayoutBarFeedbackCenter.spacerRefusal(for: items, to: container.section) else { return false }
        appState.layoutFeedback.post(refusal)
        return true
    }

    func postAssignmentRefusal(for item: MenuBarItem, experimentalSystemItemHiding: Bool) {
        guard let appState = container.appState else { return }
        MenuBarSearchItemActions.postAssignmentRefusal(for: item, to: container.section, experimentalSystemItemHiding: experimentalSystemItemHiding, appState: appState)
    }
}
