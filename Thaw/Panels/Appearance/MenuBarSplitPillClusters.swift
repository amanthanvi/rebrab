//
//  MenuBarSplitPillClusters.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

/// The separate-pills option: the split shape's trailing pill cut into one pill for each run of
/// items between spacers.
nonisolated extension MenuBarSplitPillGeometry {
    /// The frames of the spacers the trailing pill would wrap: the places it can be cut into
    /// one pill for each run of items between them.
    static func trailingDividerFrames(
        from items: [MenuBarItem],
        context: TrailingPillContext,
        mapBounds: (CGRect) -> CGRect = { $0 }
    ) -> [CGRect] {
        let isRevealingHidden = context.revealedSection == .hidden
            || context.revealedSection == .alwaysHidden
        let isRevealingAlwaysHidden = context.revealedSection == .alwaysHidden
        return items.compactMap { item -> CGRect? in
            guard MenuBarSpacerManager.isSpacerTag(item.tag),
                  shouldIncludeItemInTrailingPill(
                      item,
                      among: items,
                      context: context,
                      isRevealingHidden: isRevealingHidden,
                      isRevealingAlwaysHidden: isRevealingAlwaysHidden
                  )
            else {
                return nil
            }
            return mapBounds(item.bounds)
        }
    }

    /// Resolve the same authored and automatic groups as Layout, in the order the icons are actually drawn.
    /// Separate scattered members where an unrelated icon interrupts a group.
    static func groupDividers(
        items: [MenuBarItem],
        groups: MenuBarItemGroupSet,
        context: TrailingPillContext,
        mapBounds: (CGRect) -> CGRect
    ) -> [CGRect] {
        let visible = items.filter {
            shouldIncludeItemInTrailingPill(
                $0,
                among: items,
                context: context,
                isRevealingHidden: context.revealedSection == .hidden || context.revealedSection == .alwaysHidden,
                isRevealingAlwaysHidden: context.revealedSection == .alwaysHidden
            )
        }.map { (tag: $0.tag, frame: mapBounds($0.bounds)) }.sorted { $0.frame.minX < $1.frame.minX }

        let resolved = MenuBarItemGroupResolver.resolve(tags: visible.map { $0.tag }, groupSet: groups)
        var membership = [Int: MenuBarItemGroupOrigin]()
        for group in resolved {
            for index in group.memberIndices {
                membership[index] = group.origin
            }
        }
        return visible.indices.dropFirst().compactMap { index in
            guard membership[index - 1] != membership[index] else { return nil }
            let left = visible[index - 1].frame
            let right = visible[index].frame
            guard left.maxX <= right.minX else { return nil }
            let center = (left.maxX + right.minX) / 2
            return CGRect(x: center - 2, y: right.minY, width: 4, height: right.height)
        }
    }

    /// The narrowest pill worth drawing; anything slimmer is the gap beside a spacer, not a run of icons.
    static let minimumClusterWidth: CGFloat = 12

    /// The trailing pill cut at each divider into one rectangle for each run of items between them,
    /// left to right. With no divider inside the pill it is returned whole, and a cut that would
    /// leave nothing wide enough returns the whole pill rather than drawing nothing.
    ///
    /// - Parameters:
    ///   - trailing: The pill that wraps every trailing item, in the view's coordinates.
    ///   - dividers: The spacers' frames, in the same coordinates.
    static func clusterBounds(
        of trailing: CGRect,
        dividers: [CGRect],
        minimumWidth: CGFloat = minimumClusterWidth
    ) -> [CGRect] {
        guard trailing != .zero else { return [] }
        var pieces = [CGRect]()
        var cursor = trailing.minX
        func close(at edge: CGFloat) {
            let right = min(edge, trailing.maxX)
            if right - cursor >= minimumWidth {
                pieces.append(CGRect(x: cursor, y: trailing.minY, width: right - cursor, height: trailing.height))
            }
        }
        for divider in dividers.sorted(by: { $0.minX < $1.minX }) {
            guard divider.maxX > cursor, divider.minX < trailing.maxX else { continue }
            close(at: divider.minX)
            cursor = max(cursor, divider.maxX)
        }
        close(at: trailing.maxX)
        return pieces.isEmpty ? [trailing] : pieces
    }
}
