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
