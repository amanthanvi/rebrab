//
//  Bartender7LayoutConversion.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Turns one Bartender layout into the layout part of a Rebrab profile.
///
/// Both Bartender and Rebrab list a section's items left to right, so the
/// order carries over as it is. Rebrab's own per-item names and shortcuts come
/// from the base layout and stay; Bartender's layout replaces only membership,
/// order, groups and where new items land.
nonisolated struct Bartender7LayoutConversion {
    private(set) var snapshot: MenuBarLayoutSnapshot
    private(set) var report = Bartender7ImportReport()
    /// Whether anything landed in Always Hidden, which Rebrab must then switch on.
    private(set) var usesAlwaysHidden = false

    static let sectionKeys = ["visible", "hidden", "alwaysHidden"]

    private let knownBundleIDs: Set<String>
    private var placed = Set<String>()
    private var expandedGroups = Set<String>()
    /// Spacer keys met in the section lists; older presets don't record every one's width.
    private var spacersMet = 0

    init(_ layout: Bartender7Layout, knownBundleIDs: Set<String>, base: MenuBarLayoutSnapshot) {
        self.knownBundleIDs = knownBundleIDs
        snapshot = base
        let groupsByKey = Dictionary(layout.groups.map { (Self.groupID(of: $0.key), $0) }, uniquingKeysWith: { first, _ in first })
        var order = [String: [String]]()
        for (section, keys) in zip(Self.sectionKeys, [layout.shownKeys, layout.hiddenKeys, layout.alwaysHiddenKeys]) {
            let identifiers = place(keys, in: section, groups: groupsByKey)
            order[section] = identifiers.isEmpty ? nil : identifiers
        }
        usesAlwaysHidden = order["alwaysHidden"] != nil
        snapshot.savedSectionOrder = order
        snapshot.itemOrder = order
        snapshot.itemSectionMap = Dictionary(
            order.flatMap { section, identifiers in identifiers.map { ($0, section) } },
            uniquingKeysWith: { first, _ in first }
        )
        // Rebrab's per-app pins don't place anything on macOS 27; the layout is the item order.
        snapshot.pinnedHiddenBundleIDs = []
        snapshot.pinnedAlwaysHiddenBundleIDs = []
        snapshot.itemGroups = convertGroups(layout.groups)
        snapshot.newItemsPlacement = layout.insertionTarget.map(placement) ?? base.newItemsPlacement
        reportPresetExtras(layout)
    }

    private static func groupID(of key: String) -> String {
        if case let .group(id) = Bartender7ItemKey.parse(key, knownBundleIDs: []) {
            return id
        }
        return key
    }

    /// Rebrab identifiers in Bartender's order, at most as many as a profile keeps per section.
    private mutating func place(_ keys: [String], in section: String, groups: [String: Bartender7Layout.Group]) -> [String] {
        var identifiers = [String]()
        for key in keys where identifiers.count < ProfileImportPolicy.maxIdentifiersPerSection {
            switch Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs) {
            case let .group(id):
                // A group expands once, wherever its key first appears.
                guard expandedGroups.insert(id).inserted else { continue }
                let members = groups[id]?.memberKeys ?? []
                identifiers += members.compactMap { placeItem($0, in: section) }
            case .app:
                report.notImported(.layout, Self.subject(key), reason: .noStableName)
            case .bartender:
                report.notImported(.layout, Self.subject(key), reason: .ownItem)
            case .spacer:
                // Spacers are reported once per preset below.
                spacersMet += 1
            case let .marker(name):
                if !Bartender7ItemKey.newItemsMarkers.contains(name) {
                    report.notImported(.layout, key, reason: .defaultPlacement)
                }
            case .item, .unknownApp, .unreadable:
                if let identifier = placeItem(key, in: section) {
                    identifiers.append(identifier)
                }
            }
        }
        return Array(identifiers.prefix(ProfileImportPolicy.maxIdentifiersPerSection))
    }

    /// One named item, or nil when it can't be named or is already placed.
    private mutating func placeItem(_ key: String, in section: String) -> String? {
        let parsed = Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs)
        guard let identifier = parsed.rebrabIdentifier else {
            if case .unreadable = parsed {
                report.notImported(.layout, Self.subject(key), reason: .unreadable)
            } else if case .unknownApp = parsed {
                report.notImported(.layout, Self.subject(key), reason: .unknownApp)
            }
            return nil
        }
        guard placed.insert(identifier).inserted else {
            report.notImported(.layout, Self.subject(key), reason: .duplicateItem)
            return nil
        }
        report.imported(.layout, Self.subject(key), note: MenuBarSectionName(rawValue: section)?.localized)
        return identifier
    }

    /// An item key fit for the report. Label keys carry the item's live
    /// accessibility label, which can hold a meeting title or a reading, so
    /// only their app is named.
    static func subject(_ key: String) -> String {
        for tag in ["label:", "sourcelabel:"] where key.hasPrefix(tag) {
            let bundleID = key.dropFirst(tag.count).prefix { $0 != ":" }
            return "\(bundleID) item named by its label"
        }
        return key
    }

    private mutating func convertGroups(_ groups: [Bartender7Layout.Group]) -> MenuBarItemGroupSet? {
        var claimed = Set<String>()
        let converted = groups.compactMap { group -> MenuBarItemGroup? in
            var members = [String]()
            for key in group.memberKeys {
                if let identifier = Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs).rebrabIdentifier,
                   claimed.insert(identifier).inserted
                {
                    members.append(identifier)
                }
            }
            guard members.count >= 2 else {
                report.notImported(.groups, group.title ?? group.key, reason: .undersizedGroup)
                return nil
            }
            report.imported(.groups, group.title ?? group.key)
            return MenuBarItemGroup(name: group.title, memberIdentifiers: members)
        }
        return converted.isEmpty ? snapshot.itemGroups : MenuBarItemGroupSet(groups: converted)
    }

    /// Bartender's "before" names the item left of which new items land.
    private func placement(_ target: Bartender7Layout.InsertionTarget) -> MenuBarItemManager.NewItemsPlacement {
        let anchor = target.beforeKey.flatMap {
            Bartender7ItemKey.parse($0, knownBundleIDs: knownBundleIDs).rebrabIdentifier
        }
        return MenuBarItemManager.NewItemsPlacement(
            sectionKey: target.section,
            anchorIdentifier: anchor,
            relation: anchor == nil ? .sectionDefault : .leftOfAnchor
        )
    }

    private mutating func reportPresetExtras(_ layout: Bartender7Layout) {
        let spacers = max(layout.spacerCount, spacersMet)
        if spacers > 0 {
            report.notImported(.spacers, "\(layout.name): \(spacers) spacer(s)", reason: .spacers)
        }
        if layout.hasPerAppApprovals {
            report.notImported(.compatibility, "\(layout.name): controlCentreAllowedStates", reason: .perPresetApprovals)
        }
        if layout.insertionTarget != nil {
            report.imported(.layout, "\(layout.name): new items placement")
        }
    }
}
