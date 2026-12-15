//
//  AXStatusItemMatch+HitTest.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawAXCore

nonisolated extension AXStatusItemMatch {
    /// Whether `raw` carries any explicit accessibility label (identifier, description, or title).
    static func hasExplicitLabel(_ raw: AXRawElementLabels) -> Bool {
        raw.identifier != nil
            || raw.childIdentifier != nil
            || raw.accessibilityDescription != nil
            || raw.childDescription != nil
            || raw.title != nil
    }

    /// Resolves `raw` to `(identityTitle, canonicalTitle)` using the same precedence as enumeration.
    func resolvedLabelTitles(for raw: AXRawElementLabels) -> (resolved: String, canonical: String) {
        let axLabels = AXItemLabels(
            identifier: raw.identifier,
            childIdentifier: raw.childIdentifier,
            accessibilityDescription: raw.accessibilityDescription,
            childDescription: raw.childDescription,
            axTitle: raw.title
        )
        let (identifier, description, axTitle) = axLabels.resolved
        let displayTitle = axTitle ?? description ?? identifier ?? "Item-0"
        let resolved = MenuBarItemAXProvider.resolvedIdentityTitle(
            namespace: namespace,
            identifier: identifier,
            accessibilityDescription: description,
            axTitle: axTitle,
            displayTitle: displayTitle
        )
        let canonical = MenuBarItemTag.canonicalTitle(namespace: namespace, title: resolved)
        return (resolved, canonical)
    }

    /// Collects every present stable identifier across the expectation (or aim-pinned ID),
    /// the container, the matched bar member, and the hit leaf; refuses if any element has an
    /// internal contradiction or if any two present explicit IDs disagree, before any title check (R3).
    func explicitIdentifiersAgree(in inspection: HitTestInspection) -> Bool {
        let sources: [AXRawElementLabels?] = [
            inspection.containerLabels,
            matchedBarMemberLabels(in: inspection),
            inspection.leafLabels,
        ]
        var agreedID: String? = expectedExplicitIdentifier
        for labels in sources {
            guard let labels else { continue }
            let extracted = Self.explicitStableIdentifier(in: labels, namespace: namespace)
            if extracted.hasInternalConflict {
                return false
            }
            guard let id = extracted.id else { continue }
            if let existing = agreedID {
                if existing != id { return false }
            } else {
                agreedID = id
            }
        }
        return true
    }

    /// Returns the single consistent explicit stable identifier observed across container,
    /// matched bar member, and leaf (for pinning at aim), or `nil` if absent or conflicting.
    static func consistentExplicitIdentifier(
        in inspection: HitTestInspection,
        namespace: MenuBarItemTag.Namespace
    ) -> String? {
        let member: AXRawElementLabels? = if let children = inspection.barChildrenLabels,
                                             let index = inspection.containerBarIndex,
                                             children.indices.contains(index)
        {
            children[index]
        } else {
            nil
        }
        var agreedID: String?
        for labels in [inspection.containerLabels, member, inspection.leafLabels].compactMap(\.self) {
            let extracted = explicitStableIdentifier(in: labels, namespace: namespace)
            if extracted.hasInternalConflict { return nil }
            guard let id = extracted.id else { continue }
            if let existing = agreedID {
                if existing != id { return nil }
            } else {
                agreedID = id
            }
        }
        return agreedID
    }

    /// Live matcher evaluating a hit-test inspection:
    /// - fails closed if any AX error or deadline expiry occurred or the container was not confirmed;
    /// - compares every present explicit stable identifier across expectation, container, matched
    ///   bar member, and leaf BEFORE any title or volatile comparison (R3);
    /// - verifies live bar-child uniqueness and requires `CFEqual` container membership
    ///   (`containerBarIndex == matchedIndex`);
    /// - gives the status-item container precedence over its leaf and refuses explicit conflicts.
    func matchesHitTest(_ inspection: HitTestInspection) -> Bool {
        guard inspection.failure == nil,
              !hasDuplicateSiblingTitle,
              inspection.isConfirmedContainer,
              explicitIdentifiersAgree(in: inspection)
        else {
            return false
        }
        let containerExplicit = Self.hasExplicitLabel(inspection.containerLabels)
        let leafExplicit = inspection.leafLabels.map(Self.hasExplicitLabel) ?? false
        guard matchesBarChildren(inspection) else {
            return false
        }
        let liveCount = max(hasKnownSiblings ? 2 : 1, inspection.barChildrenLabels?.count ?? 1)
        if containerExplicit {
            guard matchesElement(rawLabels: inspection.containerLabels, siblingCount: liveCount) else {
                return false
            }
            if leafExplicit, let leaf = inspection.leafLabels {
                return !leafLabelConflictsWithContainer(container: inspection.containerLabels, leaf: leaf)
            }
            return true
        }
        if leafExplicit, let leaf = inspection.leafLabels {
            return matchesElement(rawLabels: leaf, siblingCount: liveCount)
        }
        return matchesElement(rawLabels: inspection.containerLabels, siblingCount: liveCount)
    }

    private func matchedBarMemberLabels(in inspection: HitTestInspection) -> AXRawElementLabels? {
        guard let children = inspection.barChildrenLabels,
              let index = inspection.containerBarIndex,
              children.indices.contains(index)
        else {
            return nil
        }
        return children[index]
    }

    private func matchesBarChildren(_ inspection: HitTestInspection) -> Bool {
        guard let children = inspection.barChildrenLabels else {
            return false
        }
        if isVolatileTitleOwner || isGenericItem {
            guard children.count == 1, !hasKnownSiblings else {
                return false
            }
        }
        guard case let .matched(matchedIndex) = selectUniqueIndex(in: children) else {
            return false
        }
        return inspection.containerBarIndex == matchedIndex
    }

    private func leafLabelConflictsWithContainer(
        container: AXRawElementLabels,
        leaf: AXRawElementLabels
    ) -> Bool {
        let containerID = Self.explicitStableIdentifier(in: container, namespace: namespace)
        let leafID = Self.explicitStableIdentifier(in: leaf, namespace: namespace)
        if containerID.hasInternalConflict || leafID.hasInternalConflict {
            return true
        }
        if let cID = containerID.id, let lID = leafID.id, cID != lID {
            return true
        }
        if isGenericItem {
            let leafTitles = resolvedLabelTitles(for: leaf)
            return !MenuBarItemTag.isGenericItemTitle(leafTitles.resolved)
        }
        if isVolatileTitleOwner {
            return volatileLeafConflictsWithContainer(
                container: container,
                leaf: leaf,
                containerID: containerID.id,
                leafID: leafID.id
            )
        }
        let leafTitles = resolvedLabelTitles(for: leaf)
        let containerTitles = resolvedLabelTitles(for: container)
        return leafTitles.canonical != containerTitles.canonical
    }

    private func volatileLeafConflictsWithContainer(
        container: AXRawElementLabels,
        leaf: AXRawElementLabels,
        containerID: String?,
        leafID: String?
    ) -> Bool {
        // Consistent explicit IDs on both container and leaf already passed explicitIdentifiersAgree:
        // a live-text tick between the two reads still matches.
        if containerID != nil, leafID != nil {
            return false
        }
        let containerDesc = container.accessibilityDescription ?? container.childDescription
        let leafDesc = leaf.accessibilityDescription ?? leaf.childDescription
        if let containerDesc, let leafDesc, containerDesc != leafDesc {
            return true
        }
        if let containerTitle = container.title, let leafTitle = leaf.title, containerTitle != leafTitle {
            return true
        }
        let containerPrimary = containerID ?? containerDesc ?? container.title
        let leafPrimary = leafID ?? leafDesc ?? leaf.title
        if let containerPrimary, let leafPrimary, containerPrimary != leafPrimary {
            let leafMatchesContainerText = (leafPrimary == container.title) || (leafPrimary == containerDesc)
            let containerMatchesLeafText = (containerPrimary == leaf.title) || (containerPrimary == leafDesc)
            return !leafMatchesContainerText && !containerMatchesLeafText
        }
        return false
    }
}
