//
//  LayoutBarPaddingView+CrossSectionDrop.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

extension LayoutBarPaddingView {
    /// Commits a cross-section drag drop (group or single item) and schedules a fresh concealed
    /// order write for `sourceSection` whenever an item or group leaves a concealed section
    /// (wringer 02#6, Carbon 5).
    func commitCrossSectionDrop(
        item: MenuBarItem,
        groupMembers: [MenuBarItem]?,
        members: [MenuBarItem],
        from sourceSection: MenuBarSection.Name,
        to targetSection: MenuBarSection.Name,
        orderedAs orderedForCommit: [MenuBarItem],
        controller: (any MenuBarSectionControlling)?,
        marker: LayoutNewItemsMarker?
    ) async {
        await container.appState?.itemManager.seatItemsForSectionTransition(
            members,
            to: targetSection,
            orderedAs: orderedForCommit
        ) {
            if let groupMembers {
                return commitCrossSectionGroupDrop(groupMembers, from: sourceSection, to: targetSection, marker: marker)
            }
            return Self.commitCrossSectionItemDrop(
                item,
                members: members,
                from: sourceSection,
                to: targetSection,
                orderedAs: orderedForCommit,
                controller: controller,
                appState: container.appState,
                marker: marker
            )
        }
        await container.appState?.itemManager.cacheItemsRegardless(skipRecentMoveCheck: true)
    }

    /// Returns whether the group landed.
    private func commitCrossSectionGroupDrop(
        _ groupMembers: [MenuBarItem],
        from sourceSection: MenuBarSection.Name,
        to targetSection: MenuBarSection.Name,
        marker: LayoutNewItemsMarker?
    ) -> Bool {
        if let refusal = LayoutSectionMoveUndo.assignGroup(
            groupMembers,
            to: targetSection,
            from: sourceSection,
            appState: container.appState,
            marker: marker
        ), let appState = container.appState {
            let sourceItems = appState.itemManager.itemCache.managedItems(for: sourceSection)
            appState.layoutFeedback.post(
                LayoutBarFeedbackCenter.blockedGroupMove(
                    groupName: MenuBarSearchItemActions.groupDisplayName(
                        for: groupMembers,
                        in: sourceItems,
                        appState: appState
                    ),
                    section: targetSection,
                    refusal: refusal
                ).naming(group: groupMembers)
            )
            return false
        }
        container.appState?.itemManager.writeSourceOrderAfterCrossSectionDrop(from: sourceSection, to: targetSection)
        return true
    }

    /// Returns whether the item landed. One the reveal lock refused writes no order and no concealed order: a concealed
    /// write's token would supersede a queued edit's (MB-SEC-056, #461).
    static func commitCrossSectionItemDrop(
        _ item: MenuBarItem,
        members: [MenuBarItem],
        from sourceSection: MenuBarSection.Name,
        to targetSection: MenuBarSection.Name,
        orderedAs orderedForCommit: [MenuBarItem],
        controller: (any MenuBarSectionControlling)?,
        appState: AppState?,
        marker: LayoutNewItemsMarker? = nil
    ) -> Bool {
        guard LayoutSectionMoveUndo.setSection(
            targetSection,
            of: item,
            from: sourceSection,
            controller: controller,
            appState: appState,
            undoManager: appState?.layoutUndo,
            marker: marker
        ) else { return false }
        OverflowOrderPolicy.commitPaneOrder(
            orderedForCommit,
            moved: members,
            previous: nil,
            reassigned: members,
            section: targetSection,
            controller: controller
        )
        appState?.itemManager.scheduleSectionOrderApply(for: targetSection)
        appState?.itemManager.writeSourceOrderAfterCrossSectionDrop(from: sourceSection, to: targetSection)
        return true
    }
}
