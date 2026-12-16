//
//  RebrabMenuBarBackend.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel

// MARK: - Section policy

/// Rebrab's section policy over its own section controller (ADR 0014).
///
/// Hiding is per app, through an assertion or Control Center's app list, so
/// sections are assignments rather than bands between dividers: an item's
/// section is what the controller says, and concealed items keep the
/// snapshot the controller retained while they were drawn.
nonisolated struct RebrabMenuBarBackend: MenuBarBackend {
    @MainActor
    func rebucket(
        _ cache: MenuBarItemCache,
        hider: (any HidingStateProviding)?,
        allowsAlwaysHidden: Bool
    ) -> MenuBarItemCache {
        guard let hider else { return cache }
        var result = MenuBarItemCache(displayID: cache.displayID)
        var present = Set<String>()
        var appleItems = Set<AppleMenuSwitch>()
        let assignment = hider.sectionAssignment
        for item in cache.managedItems {
            let key = item.canonicalIdentifier
            present.insert(key)
            let systemSection = AppleMenuItems.identify(key).flatMap { extra in
                appleItems.insert(extra)
                return AppleMenuItems.section(for: extra, identifier: key, in: assignment)
            }
            var section = systemSection ?? hider.section(for: item)
            if section == .alwaysHidden, !allowsAlwaysHidden {
                section = .hidden
            }
            result[section].append(item)
        }
        // Concealed items are not drawn; the controller's retained snapshots keep
        // them for the lists, as `snapshot(for:)` publishes them (RebrabSectionController+Ownerless). Publication drops
        // any whose process has quit, but keeps one published with no process while its app runs: a concealed
        // relaunch's copy (#231), a reused PID's (#263), and a host's item whose process isn't its host's, which stays
        // while the host runs (#283).
        // `layoutListing` doesn't, so its readers (`publishedListing`) keep to what publication published (#277, #282).
        for (identifier, assigned) in assignment where assigned != .visible {
            guard !present.contains(MenuBarItemTag.canonicalPersistentIdentifier(identifier)),
                  let snapshot = hider.snapshot(for: identifier)
            else { continue }
            // The same system switch can be republished by another host after a restart.
            let key = snapshot.canonicalIdentifier
            if let item = AppleMenuItems.identify(key), !appleItems.insert(item).inserted { continue }
            present.insert(key)
            let effective = AppleMenuItems.section(for: identifier, in: assignment) ?? assigned
            let section: MenuBarSectionName = effective == .alwaysHidden && !allowsAlwaysHidden ? .hidden : effective
            result[section].append(snapshot)
        }
        // A Standard assertion can also make temporary room in Visible.
        // Preserve those tiles through the same liveness filter as Hidden.
        if let controller = hider as? RebrabSectionController {
            for item in controller.overflowSnapshots + controller.zenSnapshots where controller.authoredSection(for: item.uniqueIdentifier) == .visible {
                if present.insert(item.canonicalIdentifier).inserted {
                    result[.visible].append(controller.published(item))
                }
            }
        }
        for section in MenuBarSectionName.allCases {
            result[section] = hider.ordered(result[section], in: section)
        }
        return result
    }

    /// Visible and whatever is revealed. Nothing is ever concealed, so the
    /// other sections are always empty and need no capture.
    func capturableSections(
        from requested: [MenuBarSectionName],
        revealedSection: MenuBarSectionName?
    ) -> [MenuBarSectionName] {
        requested.filter { $0 == .visible || $0 == revealedSection }
    }

    func relocationBounds(itemBounds: CGRect, windowServerBounds _: CGRect?) -> CGRect? {
        guard itemBounds.origin.x != -1, itemBounds.width > 0, itemBounds.height > 0 else {
            return nil
        }
        return itemBounds
    }

    func shouldRetainLastGoodCache(snapshotItems: [MenuBarItem], previousCachedItems: [MenuBarItem]) -> Bool {
        !previousCachedItems.isEmpty && !snapshotItems.contains { $0.tag.matchesVisibleControlItem }
    }

    func canSynthesizeControlItems(snapshotItems: [MenuBarItem]) -> Bool {
        snapshotItems.contains { $0.tag.matchesVisibleControlItem }
    }

    /// Rebrab's own icon folded into macOS's overflow (no walk lists it: an app whose items are all folded has no extras bar) or
    /// never registered once settling is over: the sections are assignments, so the scan publishes without the icon (#126).
    func canSynthesizeControlItems(snapshotItems: [MenuBarItem], withoutIcon: Bool) -> Bool {
        withoutIcon || canSynthesizeControlItems(snapshotItems: snapshotItems)
    }

    func shouldRetainLastGoodCache(snapshotItems: [MenuBarItem], previousCachedItems: [MenuBarItem], withoutIcon: Bool) -> Bool {
        !withoutIcon && shouldRetainLastGoodCache(snapshotItems: snapshotItems, previousCachedItems: previousCachedItems)
    }

    /// There is no saved layout to re-apply, so no change is worth acting on.
    func windowIDsChanged(
        previous _: Set<CGWindowID>,
        current _: Set<CGWindowID>,
        previousDisplayID _: CGDirectDisplayID?,
        currentDisplayID _: CGDirectDisplayID?
    ) -> Bool {
        false
    }

    @MainActor
    func layoutMembershipDiverged(
        savedSectionByBaseID _: [String: MenuBarSectionName],
        items _: [MenuBarItem],
        controlItems _: ControlItemPair,
        hider _: (any HidingStateProviding)?
    ) -> Bool {
        false
    }

    /// Mirrors the curated order when the manager's persist gate is open; the
    /// controller keeps membership.
    func persistLayoutSnapshot(shouldPersist: Bool) -> LayoutSnapshotAction {
        shouldPersist ? .mirrorSectionOrder : .none
    }

    var controlItemEnforcementStrategy: ControlItemEnforcementStrategy {
        .assertionDividerReorder
    }

    func allowsSectionBoundaryDividerTarget(allowExplicitOptIn: Bool) -> Bool {
        allowExplicitOptIn
    }

    func resetExecution(for target: SectionResetTarget) -> LayoutResetExecution {
        switch target {
        case .freshInstallHidden: .assignmentSweep(.hidden)
        case .allVisible: .assignmentSweep(.visible)
        case .allAlwaysHidden: .assignmentSweep(.alwaysHidden)
        }
    }

    /// Items listed only from the order table are left out: the subprocess walk doesn't list them, and its
    /// signature must match the in-process walk's. One that draws again counts (isTableListed).
    func itemCacheSignature(_ items: [MenuBarItem]) -> [String]? {
        let listed = MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0.listed }
        return items.filter { !MenuBarItemAXProvider.isTableListed($0, in: listed) }.map(\.uniqueIdentifier).sorted()
    }

    var profileLayoutStrategy: ProfileLayoutStrategy {
        .assignmentApply
    }

    var savedLayoutRestoreStrategy: SavedLayoutRestoreStrategy {
        .visibleControlOrderOnly
    }

    var classifiesSectionByDividerGeometry: Bool {
        false
    }

    var shouldCoalesceCacheRerun: Bool {
        true
    }

    var usesProfileWindowIDRelaunchHeuristic: Bool {
        false
    }

    /// Visible takes anything that is listed; a concealed section takes an
    /// item that can be hidden. Policy only: whether hiding works right now is
    /// the controller's to say (isHidingAvailable), and canMoveGroup asks it.
    @MainActor
    func canAssign(_ item: MenuBarItem, to section: MenuBarSectionName, experimentalSystemItemHiding: Bool) -> Bool {
        if item.tag.isControlItem {
            return section == .visible && item.tag.matchesVisibleControlItem
        }
        if section == .visible {
            return item.sectionManagementPolicy(experimentalSystemItemHiding: experimentalSystemItemHiding).isVisibleInLayout
        }
        // Rebrab withdraws its own spacers one at a time. Other owned items remain on the bar.
        if ThawMenuBarIdentity.owns(bundleIdentifier: item.tag.namespace.bundleIdentifier) {
            return MenuBarSpacerIdentity.matches(item.tag)
        }
        if let owner = item.tag.namespace.bundleIdentifier, AppleMenuItems.isSwitchHost(owner), Defaults.bool(forKey: .enableNativeAppHiding) {
            return AppleMenuItems.hasConsent && AppleMenuItems.identify(item.canonicalIdentifier) != nil
                && item.sectionManagementPolicy.isVisibleInLayout && !item.tag.isLayoutAnchoredSystemItem
        }
        if AppleMenuItems.requiresIndividualSwitch(item.canonicalIdentifier) {
            return AppleMenuItems.mayTemporarilyOpen(item.canonicalIdentifier) && item.tag.isMovable
        }
        return item.canBeHidden(experimentalSystemItemHiding: experimentalSystemItemHiding)
    }

    @MainActor
    func isProtectedAssignmentItem(_ item: MenuBarItem, experimentalSystemItemHiding _: Bool) -> Bool {
        item.tag.isControlItem || item.tag.isLayoutAnchoredSystemItem
    }

    @MainActor
    func canMoveGroup(
        members: [MenuBarItem],
        expectedMemberCount: Int,
        to section: MenuBarSectionName,
        experimentalSystemItemHiding: Bool,
        isHidingAvailable: Bool
    ) -> Bool {
        guard !members.isEmpty, members.count == expectedMemberCount else { return false }
        guard section == .visible || isHidingAvailable else { return false }
        return members.allSatisfy { canAssign($0, to: section, experimentalSystemItemHiding: experimentalSystemItemHiding) }
    }

    /// The items with the system's fixed trailing items moved to the end,
    /// each run keeping the order it came in.
    @MainActor
    func anchoredSystemItemsTrail(in items: [MenuBarItem]) -> [MenuBarItem] {
        let anchored = items.filter(\.tag.isLayoutAnchoredSystemItem)
        guard !anchored.isEmpty else { return items }
        return items.filter { !$0.tag.isLayoutAnchoredSystemItem } + anchored
    }

    /// items in order where order names them, and the rest after them in
    /// the order they came in.
    @MainActor
    func overflowOrderedVisibleItems(_ items: [MenuBarItem], using order: [String]) -> [MenuBarItem] {
        let rank = Dictionary(
            order.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let ranked = items.enumerated().map { offset, item in
            (item: item, rank: rank[item.uniqueIdentifier], offset: offset)
        }
        return ranked.sorted { lhs, rhs in
            switch (lhs.rank, rhs.rank) {
            case let (left?, right?): left == right ? lhs.offset < rhs.offset : left < right
            case (.some, .none): true
            case (.none, .some): false
            case (.none, .none): lhs.offset < rhs.offset
            }
        }
        .map(\.item)
    }
}
