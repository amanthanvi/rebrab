//
//  RebrabLayoutPlanner.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

/// Plans moves around the bar's fixed anchors from a supplied snapshot. Pure:
/// it reads no AX and posts no input; callers carry out the moves.
///
/// The bar is read left to right by each item's leading edge. The Clock,
/// Control Center and the other layout-anchored system items cannot move and
/// nothing may be placed past them, so an order is planned one anchored
/// segment at a time and never across an anchor.
nonisolated struct RebrabLayoutPlanner: MenuBarLayoutPlanning {
    func isEligibleForSectionOrder(_ item: MenuBarItem, section _: MenuBarSectionName) -> Bool {
        !item.isControlItem
            && !item.tag.isLayoutAnchoredSystemItem
            && !item.isNativeOverflowControl
            && !item.isSystemClone
            && item.sectionManagementPolicy.isVisibleInLayout
    }

    /// Items that are shown: on screen with a size. A collapsed divider has no
    /// width, so the target of a move is always kept.
    fileprivate func liveOrder(_ items: [MenuBarItem], keeping kept: [MenuBarItem] = []) -> [MenuBarItem] {
        let keptTags = kept.map(\.tag)
        let shown = items.filter { item in
            keptTags.contains { $0.matchesIdentity(of: item.tag) } || (item.bounds.width > 0 && item.bounds.origin.x != -1)
        }
        return MenuBarItem.sortByLeadingEdge(shown)
    }

    fileprivate func index(of item: MenuBarItem, in order: [MenuBarItem]) -> Int? {
        order.firstIndex { $0.tag.matchesIdentity(of: item.tag) }
    }

    func liveOrderSatisfiesDestination(
        items: [MenuBarItem],
        item: MenuBarItem,
        destination: MoveDestination,
        experimentalSystemItemHiding: Bool
    ) -> Bool {
        liveOrderSatisfiesDestination(
            items: items,
            item: item,
            destination: destination,
            experimentalSystemItemHiding: experimentalSystemItemHiding,
            displays: BarAxis.liveDisplayBounds()
        )
    }

    func achievableOrderSegments(
        items: [MenuBarItem],
        desiredOrder: [String],
        experimentalSystemItemHiding: Bool
    ) -> [[MenuBarItem]] {
        var segments: [[MenuBarItem]] = []
        var current: [MenuBarItem] = []
        for item in MenuBarItem.sortByLeadingEdge(items) {
            if isAnchor(item, experimentalSystemItemHiding: experimentalSystemItemHiding) {
                if !current.isEmpty { segments.append(current) }
                current = []
                continue
            }
            guard !item.isControlItem else { continue }
            current.append(item)
        }
        if !current.isEmpty { segments.append(current) }
        guard !desiredOrder.isEmpty else { return segments }
        return segments.map { $0.ranked(by: desiredOrder) }
    }

    private func isAnchor(_ item: MenuBarItem, experimentalSystemItemHiding: Bool) -> Bool {
        guard !item.isControlItem else { return false }
        return item.tag.isLayoutAnchoredSystemItem
            || !item.isPhysicallyOrderable(experimentalSystemItemHiding: experimentalSystemItemHiding)
    }

    func nextAchievableOrderMove(
        items: [MenuBarItem],
        desiredOrder: [String],
        experimentalSystemItemHiding: Bool
    ) -> (item: MenuBarItem, destination: MoveDestination)? {
        let segments = achievableOrderSegments(items: items, desiredOrder: [], experimentalSystemItemHiding: experimentalSystemItemHiding)
        for segment in segments {
            let members = Set(segment.map(\.uniqueIdentifier))
            let desired = desiredOrder.filter(members.contains)
            let live = segment.map(\.uniqueIdentifier).filter(Set(desired).contains)
            guard desired.count > 1, desired != live else { continue }
            let byID = Dictionary(segment.map { ($0.uniqueIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
            // The first slot that disagrees: put the item that belongs there after its desired predecessor.
            guard let mismatch = zip(desired, live).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset,
                  let item = byID[desired[mismatch]]
            else { continue }
            if mismatch == 0, let first = byID[live[0]] {
                return (item, .leftOfItem(first))
            }
            if let predecessor = byID[desired[mismatch - 1]] {
                return (item, .rightOfItem(predecessor))
            }
        }
        return nil
    }

    func achievableDestination(
        items: [MenuBarItem],
        item: MenuBarItem,
        desiredOrder: [String],
        experimentalSystemItemHiding: Bool
    ) -> MoveDestination? {
        let segments = achievableOrderSegments(items: items, desiredOrder: [], experimentalSystemItemHiding: experimentalSystemItemHiding)
        guard let segment = segments.first(where: { $0.contains { $0.tag.matchesIdentity(of: item.tag) } }),
              let position = desiredOrder.firstIndex(of: item.uniqueIdentifier)
        else { return nil }
        let byID = Dictionary(segment.map { ($0.uniqueIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        if let predecessor = desiredOrder[..<position].reversed().compactMap({ byID[$0] }).first {
            return .rightOfItem(predecessor)
        }
        if let successor = desiredOrder[(position + 1)...].compactMap({ byID[$0] }).first {
            return .leftOfItem(successor)
        }
        return nil
    }

    func visibleControlRestoreMove(
        items: [MenuBarItem],
        desiredOrder: [String],
        experimentalSystemItemHiding: Bool
    ) -> (item: MenuBarItem, destination: MoveDestination)? {
        visibleControlRestoreMove(
            items: items,
            desiredOrder: desiredOrder,
            experimentalSystemItemHiding: experimentalSystemItemHiding,
            displays: BarAxis.liveDisplayBounds()
        )
    }

    /// Only the side of the dividers counts. A concealed item has no live
    /// geometry, so it is taken to satisfy its section.
    func liveOrderSatisfiesSectionBoundary(
        items: [MenuBarItem],
        item: MenuBarItem,
        section: MenuBarSectionName,
        controlItems: ControlItemPair,
        experimentalSystemItemHiding _: Bool
    ) -> Bool {
        // The snapshot's geometry, not the frame the caller read earlier.
        func live(_ wanted: MenuBarItem) -> MenuBarItem {
            items.first { $0.tag.matchesIdentity(of: wanted.tag) } ?? wanted
        }
        let item = live(item)
        guard item.isOnScreen, item.bounds.width > 0, item.bounds.origin.x != -1 else { return true }
        let x = item.bounds.midX
        let hiddenEdge = live(controlItems.hidden).bounds.midX
        let alwaysHiddenEdge = controlItems.alwaysHidden.map { live($0).bounds.midX }
        switch section {
        case .visible:
            return x > hiddenEdge
        case .hidden:
            return x < hiddenEdge && (alwaysHiddenEdge.map { x > $0 } ?? true)
        case .alwaysHidden:
            guard let alwaysHiddenEdge else { return x < hiddenEdge }
            return x < alwaysHiddenEdge
        }
    }

    /// The leading-boundary insertion point: right of the divider that starts the section.
    func sectionBoundaryDestination(
        for section: MenuBarSectionName,
        controlItems: ControlItemPair,
        missingAlwaysHidden: MissingAlwaysHiddenDividerPolicy
    ) -> MoveDestination? {
        switch section {
        case .visible:
            return .rightOfItem(controlItems.hidden)
        case .hidden:
            if let alwaysHidden = controlItems.alwaysHidden { return .rightOfItem(alwaysHidden) }
            return .leftOfItem(controlItems.hidden)
        case .alwaysHidden:
            if let alwaysHidden = controlItems.alwaysHidden { return .leftOfItem(alwaysHidden) }
            switch missingAlwaysHidden {
            case .fallbackToHidden: return .leftOfItem(controlItems.hidden)
            case .skip: return nil
            }
        }
    }

    /// Dividers mark the reveal order only; Rebrab hides by app, so a divider
    /// that drifted conceals nothing and is not chased.
    func dividerMoveDestination(
        items _: [MenuBarItem],
        sectionAssignment _: [String: MenuBarSectionName],
        controlItems _: ControlItemPair,
        experimentalSystemItemHiding _: Bool
    ) -> MoveDestination? {
        nil
    }

    func orderDescription(_ items: [MenuBarItem]) -> String {
        MenuBarItem.sortByLeadingEdge(items).map(\.logString).joined(separator: " | ")
    }
}

nonisolated extension [MenuBarItem] {
    /// These items in order where order names them, and the rest after them in the order they came in.
    func ranked(by order: [String]) -> [MenuBarItem] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return enumerated()
            .map { (rank: rank[$1.uniqueIdentifier] ?? .max, offset: $0, item: $1) }
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
            .map(\.item)
    }
}

nonisolated extension RebrabLayoutPlanner {
    /// Display index whose top menu bar band contains `frame` using 2D display containment +
    /// top-band distance (matching `MenuBarItem.isParkedOffMenuBarBand`), so vertically stacked
    /// displays never misattribute items and legitimate negative X coordinates stay valid.
    static func barIndex(of frame: CGRect, in displays: [CGRect]) -> Int? {
        guard frame.origin.x != -1, frame.height > 0 else { return nil }
        guard !displays.isEmpty else {
            return frame.midY >= 0 && frame.midY <= MenuBarItem.maxBarBandMidY ? 0 : nil
        }
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        return displays.firstIndex { screen in
            screen.contains(centre) && frame.midY - screen.minY <= MenuBarItem.maxBarBandMidY
        }
    }

    /// Whether an endpoint (`item` or `target`) is actually seated on a display's menu bar band.
    /// Rejects `x == -1`, non-positive height, off-band parked coordinates, and zero-width items
    /// except an unparked collapsed section-boundary divider when allowed as a target.
    static func isSeatedOnBar(
        _ item: MenuBarItem,
        allowZeroWidthBoundaryDivider: Bool,
        displays: [CGRect]
    ) -> Bool {
        guard item.bounds.origin.x != -1, item.bounds.height > 0 else { return false }
        let hasValidWidth = if allowZeroWidthBoundaryDivider, item.tag.matchesSectionBoundaryControlItem {
            item.bounds.width >= 0
        } else {
            item.bounds.width > 0
        }
        guard hasValidWidth else { return false }
        return barIndex(of: item.bounds, in: displays) != nil
    }

    func liveOrderSatisfiesDestination(
        items: [MenuBarItem],
        item: MenuBarItem,
        destination: MoveDestination,
        experimentalSystemItemHiding _: Bool,
        displays: [CGRect]
    ) -> Bool {
        let target = destination.targetItem
        let order = liveOrder(items, keeping: [item, target])
        guard let itemIndex = index(of: item, in: order), let targetIndex = index(of: target, in: order) else {
            return false
        }
        let liveItem = order[itemIndex]
        let liveTarget = order[targetIndex]
        guard Self.isSeatedOnBar(liveItem, allowZeroWidthBoundaryDivider: false, displays: displays),
              Self.isSeatedOnBar(liveTarget, allowZeroWidthBoundaryDivider: true, displays: displays),
              let itemBar = Self.barIndex(of: liveItem.bounds, in: displays),
              let targetBar = Self.barIndex(of: liveTarget.bounds, in: displays),
              itemBar == targetBar
        else {
            return false
        }
        // Only zero-width items (collapsed dividers) may sit between the two on the same bar.
        // Off-band parked peers (barIndex == nil) stay in `between`; only peers positively seated
        // on *another* display's bar band are excluded (wringer 02#7, Carbon 6).
        let between: ArraySlice<MenuBarItem> = if destination.isRightward {
            itemIndex > targetIndex ? order[(targetIndex + 1) ..< itemIndex] : []
        } else {
            itemIndex < targetIndex ? order[(itemIndex + 1) ..< targetIndex] : []
        }
        let sameBarOrUnseated = between.filter { peer in
            guard !displays.isEmpty, let peerBar = Self.barIndex(of: peer.bounds, in: displays) else {
                return true
            }
            return peerBar == targetBar
        }
        let isOnCorrectSide = destination.isRightward ? itemIndex > targetIndex : itemIndex < targetIndex
        return isOnCorrectSide && sameBarOrUnseated.allSatisfy { $0.bounds.width <= 1 || $0.isControlItem }
    }

    func visibleControlRestoreMove(
        items: [MenuBarItem],
        desiredOrder: [String],
        experimentalSystemItemHiding: Bool,
        displays: [CGRect]
    ) -> (item: MenuBarItem, destination: MoveDestination)? {
        guard let control = items.first(where: \.tag.matchesVisibleControlItem),
              let position = desiredOrder.firstIndex(of: control.uniqueIdentifier)
        else { return nil }
        let byID = Dictionary(items.map { ($0.uniqueIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let destination: MoveDestination? = if let predecessor = desiredOrder[..<position].reversed().compactMap({ byID[$0] }).first {
            .rightOfItem(predecessor)
        } else if let successor = desiredOrder[(position + 1)...].compactMap({ byID[$0] }).first {
            .leftOfItem(successor)
        } else {
            nil
        }
        guard let destination,
              !liveOrderSatisfiesDestination(
                  items: items,
                  item: control,
                  destination: destination,
                  experimentalSystemItemHiding: experimentalSystemItemHiding,
                  displays: displays
              )
        else { return nil }
        return (control, destination)
    }
}
