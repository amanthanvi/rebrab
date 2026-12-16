//
//  LayoutDropCommit.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Carries out a drop made in the reorder editor through the same paths the
/// keyboard and the item menu use: record the order, then let the manager apply it.
@MainActor
enum LayoutDropCommit {
    struct Drop {
        let items: [MenuBarItem]
        let source: MenuBarSection.Name
        let target: MenuBarSection.Name
        let previousTargetOrder: [MenuBarItem]
        let targetOrder: [MenuBarItem]
        /// Several separate items that land in targetOrder. Without it, several items are a group,
        /// which lands in the target's stored order.
        var isBatch = false
    }

    /// Posts the reason and returns true when the drop cannot be carried out.
    static func refuses(_ drop: Drop, appState: AppState) -> Bool {
        guard let first = drop.items.first else { return true }
        if drop.target != .visible, drop.items.contains(where: \.tag.matchesVisibleControlItem) {
            appState.layoutFeedback.post(
                LayoutBarFeedbackCenter.Refusal(
                    title: String(
                        localized: "“\(Constants.displayName)” couldn’t move to \(MenuBarSection.Name.visible.localizedName)",
                        comment: "Title shown when the Rebrab control icon is dropped outside the Visible section"
                    ),
                    message: String(
                        localized: "The \(Constants.displayName) icon has to stay in Visible.",
                        comment: "Explanation shown when the Rebrab control icon is dropped outside the Visible section"
                    )
                )
            )
            return true
        }
        let systemItemHiding = appState.settings.layout.enableExperimentalSystemItemHiding
        if drop.source == drop.target {
            let reorderable = systemItemHiding && LayoutBarPaddingView.allowsAnchoredSystemItemReordering(appState: appState)
            guard drop.target == .visible,
                  let fixed = drop.items.first(where: { !$0.isPhysicallyOrderable(experimentalSystemItemHiding: reorderable) })
            else {
                return false
            }
            appState.layoutFeedback.post(LayoutBarFeedbackCenter.itemNotMovable(itemName: fixed.displayName).naming(items: [fixed.uniqueIdentifier]))
            return true
        }
        // A group is checked as a whole when it is assigned, so only a single item is gated here.
        guard drop.items.count == 1,
              !MenuBarBackendProvider.current.canAssign(first, to: drop.target, experimentalSystemItemHiding: systemItemHiding)
        else {
            return false
        }
        MenuBarSearchItemActions.postAssignmentRefusal(
            for: first,
            to: drop.target,
            experimentalSystemItemHiding: systemItemHiding,
            appState: appState
        )
        return true
    }

    /// Records a drop into a section that is not physically live. Only a lane change reassigns the
    /// item, so an Always Hidden item folded into Hidden keeps its assignment on a same-lane drop. Returns whether it
    /// landed: a reassignment the controller refused (the reveal lock, MB-SEC-056) records no order either.
    @discardableResult
    static func recordIntent(
        of item: MenuBarItem,
        orderedAs orderedItems: [MenuBarItem],
        from source: MenuBarSection.Name,
        to target: MenuBarSection.Name,
        controller: (any MenuBarSectionControlling)?,
        appState: AppState? = nil,
        undoManager: UndoManager? = nil,
        previous: [MenuBarItem]? = nil,
        marker: LayoutNewItemsMarker? = nil
    ) -> Bool {
        if source != target {
            guard LayoutSectionMoveUndo.setSection(target, of: item, from: source, controller: controller, appState: appState, undoManager: undoManager, marker: marker) else {
                return false
            }
        }
        OverflowOrderPolicy.commitPaneOrder(orderedItems, moved: [item], previous: previous, reassigned: source != target ? [item] : [], section: target, controller: controller)
        return true
    }

    /// Records an anchored item or closed-row drop, then schedules its apply. A refused
    /// assignment must leave the marker, history and any queued concealed write alone (#461).
    static func recordBarDrop(
        of item: MenuBarItem,
        orderedAs orderedItems: [MenuBarItem],
        from source: MenuBarSection.Name,
        to target: MenuBarSection.Name,
        controller: (any MenuBarSectionControlling)?,
        appState: AppState?,
        previous: [MenuBarItem]?,
        marker: LayoutNewItemsMarker? = nil
    ) -> Bool {
        let undoManager = appState?.layoutUndo
        guard recordIntent(of: item, orderedAs: orderedItems, from: source, to: target, controller: controller, appState: appState, undoManager: undoManager, previous: previous, marker: marker) else {
            return false
        }
        if let appState {
            if source == target {
                let inverse = marker?.apply(to: appState)
                LayoutReorderUndo.register(orderedItems, previous: previous, of: item, section: target, appState: appState, marker: inverse)
            }
            appState.itemManager.scheduleSectionOrderApply(for: target)
            Task { await appState.itemManager.cacheItemsRegardless(skipRecentMoveCheck: true) }
        }
        return true
    }
}
