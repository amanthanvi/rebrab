//
//  PositiveItemIdentity.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import ThawAXCore

/// Positive item-identity verification across fresh item reads, own-app AX bars,
/// MenuBarAgent hosted bars, and direct AX hit-tests (wringer 02#5).
///
/// Never guesses from geometry or a bare sole child whose labels disagree.
nonisolated enum PositiveItemIdentity {
    /// Whether the app's current live process owns any sibling other than `item`.
    ///
    /// Counts only live cache items, live non-ownerless retained snapshots naming the
    /// same current process, and (when present) MenuBarAgent's last drawn snapshot.
    /// Ignores stale 30-day `record.assignment` keys, ownerless snapshots, and earlier PIDs
    /// so a single-item app whose `Item-0` renumbered to `Item-3` after relaunch still opens.
    static func hasKnownSiblings(
        for item: MenuBarItem,
        liveItems: [MenuBarItem],
        retainedSnapshots: [MenuBarItem] = [],
        pid: (MenuBarItem) -> pid_t = { ItemOwnerLookup.pid(for: $0) },
        lastRead: MenuBarSnapshot? = nil
    ) -> Bool {
        let ownerPID = pid(item)
        guard ownerPID > 0 else { return true }
        let liveSibling = liveItems.contains {
            $0.uniqueIdentifier != item.uniqueIdentifier
                && !$0.isControlItem
                && pid($0) == ownerPID
        }
        if liveSibling { return true }
        let retainedSibling = retainedSnapshots.contains { snapshot in
            guard snapshot.uniqueIdentifier != item.uniqueIdentifier,
                  !snapshot.isControlItem,
                  let snapshotPID = snapshot.sourcePID ?? (snapshot.ownerPID > 0 ? snapshot.ownerPID : nil),
                  snapshotPID > 0
            else {
                return false
            }
            return snapshotPID == ownerPID
        }
        if retainedSibling { return true }
        if let lastRead {
            let drawnCount = lastRead.items.count { $0.kind == .statusItem && $0.ownerPID == ownerPID }
            if drawnCount > 1 { return true }
        }
        return false
    }

    /// Whether another live item of the same current process shares `item`'s canonical title
    /// (for example, duplicate labels or collapsed dynamic metrics like `"#°C"`).
    static func hasDuplicateSiblingTitle(
        for item: MenuBarItem,
        liveItems: [MenuBarItem],
        retainedSnapshots: [MenuBarItem] = [],
        pid: (MenuBarItem) -> pid_t = { ItemOwnerLookup.pid(for: $0) }
    ) -> Bool {
        let ownerPID = pid(item)
        guard ownerPID > 0 else { return false }
        let expected = item.tag.canonicalTitle
        let sameTitleLive = liveItems.contains {
            $0.uniqueIdentifier != item.uniqueIdentifier
                && !$0.isControlItem
                && pid($0) == ownerPID
                && $0.tag.canonicalTitle == expected
        }
        if sameTitleLive { return true }
        return retainedSnapshots.contains { snapshot in
            guard snapshot.uniqueIdentifier != item.uniqueIdentifier,
                  !snapshot.isControlItem,
                  let snapshotPID = snapshot.sourcePID ?? (snapshot.ownerPID > 0 ? snapshot.ownerPID : nil),
                  snapshotPID == ownerPID
            else {
                return false
            }
            return snapshot.tag.canonicalTitle == expected
        }
    }

    /// Finds the unique fresh item positively matching `item`, or `nil` when identity
    /// cannot be proved without guessing.
    ///
    /// Generic (`Item-N`), volatile-title, duplicate-title, and canonicalized-placeholder
    /// items check single-item ambiguity (`freshSameOwner.count == 1 && !hasKnownSiblings`)
    /// BEFORE matching `(windowID, tag)` because macOS 27 synthetic window IDs hash
    /// `(namespace, title, instanceIndex)`, so a surviving sibling renumbered from index 1
    /// to index 0 carries the exact same `(windowID, tag)` as departed index 0 (wringer 02#5).
    static func matchFreshItem(
        for item: MenuBarItem,
        among fresh: [MenuBarItem],
        hasKnownSiblings: Bool,
        hasDuplicateSiblingTitle: Bool = false,
        resolvedPID: (MenuBarItem) -> pid_t = { ItemOwnerLookup.pid(for: $0) }
    ) -> MenuBarItem? {
        let freshSameOwner = sameOwnerFreshItems(for: item, among: fresh, resolvedPID: resolvedPID)
        guard !freshSameOwner.isEmpty else { return nil }

        let isGeneric = MenuBarItemTag.isGenericItemTitle(item.tag.title)
        let isVolatile = item.tag.namespace.bundleIdentifier.map(MenuBarItemTag.hasVolatileTitles) ?? false
        let isCollapsedPlaceholder = item.tag.canonicalTitle != item.tag.title
        if isGeneric || isVolatile || hasDuplicateSiblingTitle || isCollapsedPlaceholder || item.tag.instanceIndex > 0 {
            return matchAmbiguousSoleItem(
                for: item,
                freshSameOwner: freshSameOwner,
                hasKnownSiblings: hasKnownSiblings,
                isGeneric: isGeneric,
                isVolatile: isVolatile
            )
        }

        // Distinctly named item: require a unique canonical title among the owner's fresh items
        // and refuse matching a freshly generic or collapsed-placeholder candidate.
        let expectedCanonical = item.tag.canonicalTitle
        let canonicalMatches = freshSameOwner.filter { candidate in
            (item.tag.matchesVisibleControlItem && candidate.tag.matchesVisibleControlItem)
                || (candidate.tag.namespace == item.tag.namespace && candidate.tag.canonicalTitle == expectedCanonical)
        }
        guard canonicalMatches.count == 1,
              let only = canonicalMatches.first,
              !MenuBarItemTag.isGenericItemTitle(only.tag.title),
              only.tag.canonicalTitle == only.tag.title
        else {
            return nil
        }
        if only.windowID == item.windowID, only.tag == item.tag {
            return only
        }
        return only.tag.matchesIdentity(of: item.tag) ? only : nil
    }

    static func sameOwnerFreshItems(
        for item: MenuBarItem,
        among fresh: [MenuBarItem],
        resolvedPID: (MenuBarItem) -> pid_t = { ItemOwnerLookup.pid(for: $0) }
    ) -> [MenuBarItem] {
        let targetPID = resolvedPID(item)
        return fresh.filter { candidate in
            guard !candidate.isSystemClone,
                  !candidate.isNativeOverflowControl,
                  !RebrabSectionController.isOwnerless(candidate),
                  candidate.hasSameOwner(as: item)
            else {
                return false
            }
            if targetPID > 0 {
                let candidatePID = resolvedPID(candidate)
                if candidatePID > 0, candidatePID != targetPID {
                    return false
                }
            }
            return true
        }
    }

    private static func matchAmbiguousSoleItem(
        for item: MenuBarItem,
        freshSameOwner: [MenuBarItem],
        hasKnownSiblings: Bool,
        isGeneric: Bool,
        isVolatile: Bool
    ) -> MenuBarItem? {
        guard freshSameOwner.count == 1, !hasKnownSiblings, let sole = freshSameOwner.first else {
            return nil
        }
        if isVolatile {
            return sole
        }
        if isGeneric {
            return sole.tag.matchesIdentity(of: item.tag) ? sole : nil
        }
        return sole.tag.namespace == item.tag.namespace
            && sole.tag.canonicalTitle == item.tag.canonicalTitle ? sole : nil
    }
}

/// App-target AX element identity expectation built from a `MenuBarItem`, using
/// `MenuBarItemAXProvider.resolvedIdentityTitle(...)` so enumeration and press
/// resolve `AXIdentifier`, `ChronoControlIdentity`, and canonicalized titles identically.
nonisolated struct AXStatusItemMatch: Equatable, Sendable {
    enum ElementSelection: Equatable {
        case matched(Int)
        case notFound
        case ambiguous
    }

    let namespace: MenuBarItemTag.Namespace
    let expectedIdentityTitle: String
    /// Non-placeholder explicit stable identifier when supplied explicitly or pinned from
    /// the confirmed aim container, checked before volatile canonicalization.
    let expectedExplicitIdentifier: String?
    let isGenericItem: Bool
    let isVolatileTitleOwner: Bool
    let hasKnownSiblings: Bool
    let hasDuplicateSiblingTitle: Bool

    init(
        item: MenuBarItem,
        hasKnownSiblings: Bool,
        hasDuplicateSiblingTitle: Bool = false,
        expectedExplicitIdentifier: String? = nil
    ) {
        self.namespace = item.tag.namespace
        self.expectedIdentityTitle = item.tag.canonicalTitle
        self.isGenericItem = MenuBarItemTag.isGenericItemTitle(item.tag.title)
        self.isVolatileTitleOwner = item.tag.namespace.bundleIdentifier
            .map(MenuBarItemTag.hasVolatileTitles) ?? false
        self.hasKnownSiblings = hasKnownSiblings
        self.hasDuplicateSiblingTitle = hasDuplicateSiblingTitle
        self.expectedExplicitIdentifier = expectedExplicitIdentifier.flatMap {
            Self.normalizedExplicitIdentifier($0, namespace: item.tag.namespace)
        }
    }

    private init(
        namespace: MenuBarItemTag.Namespace,
        expectedIdentityTitle: String,
        expectedExplicitIdentifier: String?,
        isGenericItem: Bool,
        isVolatileTitleOwner: Bool,
        hasKnownSiblings: Bool,
        hasDuplicateSiblingTitle: Bool
    ) {
        self.namespace = namespace
        self.expectedIdentityTitle = expectedIdentityTitle
        self.expectedExplicitIdentifier = expectedExplicitIdentifier
        self.isGenericItem = isGenericItem
        self.isVolatileTitleOwner = isVolatileTitleOwner
        self.hasKnownSiblings = hasKnownSiblings
        self.hasDuplicateSiblingTitle = hasDuplicateSiblingTitle
    }

    /// Pins an explicit stable identifier observed during aim onto this expectation when
    /// none was already fixed, so post-settle and in-tap checks refuse explicit ID drift.
    func pinningExplicitIdentifier(_ explicitID: String?) -> AXStatusItemMatch {
        guard expectedExplicitIdentifier == nil,
              let normalized = Self.normalizedExplicitIdentifier(explicitID, namespace: namespace)
        else {
            return self
        }
        return AXStatusItemMatch(
            namespace: namespace,
            expectedIdentityTitle: expectedIdentityTitle,
            expectedExplicitIdentifier: normalized,
            isGenericItem: isGenericItem,
            isVolatileTitleOwner: isVolatileTitleOwner,
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
        )
    }

    static func normalizedExplicitIdentifier(
        _ raw: String?,
        namespace: MenuBarItemTag.Namespace
    ) -> String? {
        guard let stable = MenuBarItemAXProvider.stableAXIdentifier(raw) else { return nil }
        if namespace == .menuBarAgent,
           let chrono = ChronoControlIdentity.stableIdentity(forAXIdentifier: stable)
        {
            return chrono
        }
        return stable
    }

    /// Extracts an element's explicit stable AX identifier before any volatile canonicalization,
    /// flagging internal contradiction when container and direct-child stable IDs disagree.
    static func explicitStableIdentifier(
        in raw: AXRawElementLabels,
        namespace: MenuBarItemTag.Namespace
    ) -> (id: String?, hasInternalConflict: Bool) {
        let direct = normalizedExplicitIdentifier(raw.identifier, namespace: namespace)
        let child = normalizedExplicitIdentifier(raw.childIdentifier, namespace: namespace)
        if let direct, let child, direct != child {
            return (nil, true)
        }
        return (direct ?? child, false)
    }

    /// Whether an AX element with `rawLabels` among `siblingCount` extras-bar items
    /// positively matches this item. Compares explicit identifiers before volatile canonicalization.
    func matchesElement(
        rawLabels: AXRawElementLabels,
        siblingCount: Int,
        fallbackIndex: Int = 0
    ) -> Bool {
        if hasDuplicateSiblingTitle {
            return false
        }
        let explicit = Self.explicitStableIdentifier(in: rawLabels, namespace: namespace)
        if explicit.hasInternalConflict {
            return false
        }
        if let rawExplicitID = explicit.id,
           let expectedExplicitIdentifier,
           rawExplicitID != expectedExplicitIdentifier
        {
            return false
        }
        let axLabels = AXItemLabels(
            identifier: rawLabels.identifier,
            childIdentifier: rawLabels.childIdentifier,
            accessibilityDescription: rawLabels.accessibilityDescription,
            childDescription: rawLabels.childDescription,
            axTitle: rawLabels.title
        )
        let (identifier, description, axTitle) = axLabels.resolved

        if isVolatileTitleOwner {
            return siblingCount == 1 && !hasKnownSiblings
        }
        if isGenericItem {
            guard siblingCount == 1, !hasKnownSiblings else { return false }
            let fallbackTitle = "Item-\(fallbackIndex)"
            let displayTitle = axTitle ?? description ?? identifier ?? fallbackTitle
            let resolved = MenuBarItemAXProvider.resolvedIdentityTitle(
                namespace: namespace,
                identifier: identifier,
                accessibilityDescription: description,
                axTitle: axTitle,
                displayTitle: displayTitle
            )
            // Accept only when the sole AX child is still unnamed (Item-N), never a newly named sibling.
            return MenuBarItemTag.isGenericItemTitle(resolved)
        }

        let fallbackTitle = "Item-\(fallbackIndex)"
        let displayTitle = axTitle ?? description ?? identifier ?? fallbackTitle
        let resolved = MenuBarItemAXProvider.resolvedIdentityTitle(
            namespace: namespace,
            identifier: identifier,
            accessibilityDescription: description,
            axTitle: axTitle,
            displayTitle: displayTitle
        )
        let canonical = MenuBarItemTag.canonicalTitle(namespace: namespace, title: resolved)
        return canonical == expectedIdentityTitle
    }

    /// Selects the unique matching child index from an extras bar's raw labels,
    /// refusing ambiguous multi-matches instead of breaking ties by geometry.
    func selectUniqueIndex(in elementsLabels: [AXRawElementLabels]) -> ElementSelection {
        let count = elementsLabels.count
        guard count > 0 else { return .notFound }
        var fallbackIndex = 0
        var matchedIndices: [Int] = []
        for (idx, raw) in elementsLabels.enumerated() {
            let axLabels = AXItemLabels(
                identifier: raw.identifier,
                childIdentifier: raw.childIdentifier,
                accessibilityDescription: raw.accessibilityDescription,
                childDescription: raw.childDescription,
                axTitle: raw.title
            )
            let (identifier, description, axTitle) = axLabels.resolved
            let currentFallback = fallbackIndex
            if axTitle == nil, description == nil, identifier == nil {
                fallbackIndex += 1
            }
            if matchesElement(rawLabels: raw, siblingCount: count, fallbackIndex: currentFallback) {
                matchedIndices.append(idx)
            }
        }
        switch matchedIndices.count {
        case 0:
            return .notFound
        case 1:
            return .matched(matchedIndices[0])
        default:
            return .ambiguous
        }
    }
}
