//
//  LayoutNewItemsMarker.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawLayout

/// A tile can take the marker's anchor with it. Capture the preview before either bar thaws,
/// but save it only when the move lands. The undo step keeps values, never the bars or their tiles.
@MainActor
struct LayoutNewItemsMarker {
    private let before: NewItemsPlacement
    private let after: NewItemsPlacement
    private let section: MenuBarSectionName
    private let presentationID: UUID?
    private let profileID: UUID?

    static func capture(
        from source: LayoutBarContainer?,
        to target: LayoutBarContainer,
        moving items: [MenuBarItem]
    ) -> Self? {
        guard let state = target.appState else { return nil }
        if target.section == state.itemManager.effectiveNewItemsSection {
            return capture(in: target, excluding: [])
        }
        guard source?.appState === state else { return nil }
        return removing(items, from: source)
    }

    /// A handle drag has a drop line instead of rearranged tiles. Its old slot is bounded
    /// by the nearest neighbours that stay behind, even if the group spans the badge.
    static func removing(_ items: [MenuBarItem], from row: LayoutBarContainer?) -> Self? {
        guard let row, let anchor = row.appState?.itemManager.newItemsPlacement.anchorIdentifier else { return nil }
        let departing = Set(items.map(\.canonicalIdentifier))
        guard departing.contains(MenuBarItemTag.canonicalPersistentIdentifier(anchor)) else { return nil }
        return capture(in: row, excluding: departing)
    }

    private static func capture(in row: LayoutBarContainer, excluding departing: Set<String>) -> Self? {
        guard let state = row.appState, state.itemManager.effectiveNewItemsSection == row.section,
              row.arrangedViews.contains(where: \.isNewItemsBadge)
        else { return nil }
        let manager = state.itemManager
        let placement = Self.placement(in: row.section, views: row.arrangedViews, excluding: departing)
        guard placement != manager.newItemsPlacement else { return nil }
        return Self(before: manager.newItemsPlacement, after: placement, section: row.section, presentationID: row.presentationID, profileID: state.profileManager.activeProfileID)
    }

    /// The right neighbour wins, then the left. A badge alone resets to the section default.
    static func placement(
        in section: MenuBarSectionName,
        views: [LayoutBarArrangedView],
        excluding departing: Set<String> = []
    ) -> NewItemsPlacement {
        if let index = views.firstIndex(where: \.isNewItemsBadge) {
            let right = LayoutBarPaddingView.layoutItemsForPersistence(from: Array(views.dropFirst(index + 1)))
            if let item = right.first(where: { !departing.contains($0.canonicalIdentifier) }) {
                return NewItemsPlacement(sectionKey: section.rawValue, anchorIdentifier: item.canonicalIdentifier, relation: .leftOfAnchor)
            }
            let left = LayoutBarPaddingView.layoutItemsForPersistence(from: Array(views.prefix(index)))
            if let item = left.last(where: { !departing.contains($0.canonicalIdentifier) }) {
                return NewItemsPlacement(sectionKey: section.rawValue, anchorIdentifier: item.canonicalIdentifier, relation: .rightOfAnchor)
            }
        }
        return NewItemsPlacement(sectionKey: section.rawValue, anchorIdentifier: nil, relation: .sectionDefault)
    }

    var inverse: Self {
        Self(before: after, after: before, section: section, presentationID: presentationID, profileID: profileID)
    }

    /// A later badge edit, a profile switch or a relock while seating wins over this preview.
    /// Returns the inverse only if the change landed.
    @discardableResult
    func apply(to state: AppState) -> Self? {
        let manager = state.itemManager
        guard manager.newItemsPlacement == before, manager.effectiveNewItemsSection == section,
              state.profileManager.activeProfileID == profileID, state.menuBarManager.layoutHold == nil,
              LayoutBar.coveringLockedSection(
                  section: section,
                  alwaysHiddenEnabled: state.settings.layout.enableAlwaysHiddenSection,
                  locked: state.menuBarManager.revealGate.lockedSections(for: presentationID)
              ) == nil
        else { return nil }
        manager.applyNewItemsPlacement(after)
        return inverse
    }
}
