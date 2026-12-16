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
    private var concealed = [String: String]()
    private var expandedGroups = Set<String>()
    private var spacers: Bartender7Spacers
    private var anchors = [String: String]()

    init(_ layout: Bartender7Layout, knownBundleIDs: Set<String>, base: MenuBarLayoutSnapshot) {
        self.knownBundleIDs = knownBundleIDs
        snapshot = base
        spacers = layout.spacers
        let groupsByKey = Dictionary(layout.groups.map { (Self.groupID(of: $0.key), $0) }, uniquingKeysWith: { first, _ in first })
        // The positions table can include a hidden item under another spelling.
        // Resolve these aliases before the visible section claims any of them.
        for (section, keys) in [("hidden", layout.hiddenKeys), ("alwaysHidden", layout.alwaysHiddenKeys)] {
            for key in keys {
                if let id = Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs).rebrabIdentifier {
                    concealed[id] = section
                }
            }
        }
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
        snapshot.spacers = spacers.descriptors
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
                let room = ProfileImportPolicy.maxIdentifiersPerSection - identifiers.count
                let members = expand(groups[id], id: id, in: section, room: room)
                if let first = members.first { anchors[key] = first }
                identifiers += members
            case .bartender:
                report.notImported(.layout, Self.subject(key), reason: .ownItem)
            case .spacer:
                if let identifier = spacers.place(key) {
                    anchors[key] = identifier
                    identifiers.append(identifier)
                }
            case let .marker(name):
                if !Bartender7ItemKey.newItemsMarkers.contains(name) {
                    report.notImported(.layout, key, reason: .defaultPlacement)
                }
            case .item, .app, .unknownApp, .unreadable:
                if let identifier = placeItem(key, in: section) {
                    identifiers.append(identifier)
                }
            }
        }
        return Array(identifiers.prefix(ProfileImportPolicy.maxIdentifiersPerSection))
    }

    private mutating func expand(_ group: Bartender7Layout.Group?, id: String, in section: String, room: Int) -> [String] {
        guard expandedGroups.insert(id).inserted else { return [] }
        guard let group else {
            report.notImported(.groups, id, reason: .unreadable)
            return []
        }
        var members = [String]()
        for key in group.memberKeys where members.count < room {
            if let identifier = placeItem(key, in: section) {
                members.append(identifier)
            }
        }
        return members
    }

    /// One named item, or nil when it can't be named or is already placed.
    private mutating func placeItem(_ key: String, in section: String) -> String? {
        let parsed = Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs)
        guard let identifier = parsed.rebrabIdentifier else {
            let reason: Bartender7ImportReason = switch parsed {
            case .app: .noStableName
            case .unknownApp: .unknownApp
            default: .unreadable
            }
            report.notImported(.layout, Self.subject(key), reason: reason)
            return nil
        }
        guard concealed[identifier] ?? section == section, placed.insert(identifier).inserted else {
            report.notImported(.layout, Self.subject(key), reason: .duplicateItem)
            return nil
        }
        report.imported(.layout, Self.subject(key), note: MenuBarSectionName(rawValue: section)?.localized)
        return identifier
    }

    /// An item key fit for the report. Label keys carry the item's live
    /// accessibility label, which can hold a meeting title or a reading, so
    /// only their app is named.
    private static func subject(_ key: String) -> Bartender7ImportReport.Subject {
        for tag in ["label:", "sourcelabel:"] where key.hasPrefix(tag) {
            let bundleID = String(key.dropFirst(tag.count).prefix { $0 != ":" })
            return .init(id: "\(bundleID) item named by its label", caption: "\(bundleID) item named by its label")
        }
        return .init(id: key, caption: nil)
    }

    private mutating func convertGroups(_ groups: [Bartender7Layout.Group]) -> MenuBarItemGroupSet? {
        var claimed = Set<String>()
        let converted = groups.compactMap { group -> MenuBarItemGroup? in
            var members = [String]()
            var unique = Set<String>()
            for key in group.memberKeys {
                if let identifier = Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs).rebrabIdentifier,
                   !claimed.contains(identifier), unique.insert(identifier).inserted
                {
                    members.append(identifier)
                }
            }
            guard members.count >= 2 else {
                report.notImported(.groups, group.title ?? group.key, reason: .undersizedGroup)
                return nil
            }
            claimed.formUnion(members)
            report.imported(.groups, group.title ?? group.key)
            return MenuBarItemGroup(name: group.title, memberIdentifiers: members)
        }
        return converted.isEmpty ? snapshot.itemGroups : MenuBarItemGroupSet(groups: converted)
    }

    /// Bartender's "before" names the item left of which new items land.
    private func placement(_ target: Bartender7Layout.InsertionTarget) -> MenuBarItemManager.NewItemsPlacement {
        let anchor = target.beforeKey.flatMap { key -> String? in
            guard let id = anchors[key] ?? spacers.anchor(for: key) ?? Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs).rebrabIdentifier,
                  snapshot.itemSectionMap?[id] == target.section else { return nil }
            return id
        }
        return MenuBarItemManager.NewItemsPlacement(
            sectionKey: target.section,
            anchorIdentifier: anchor,
            relation: anchor == nil ? .sectionDefault : .leftOfAnchor
        )
    }

    private mutating func reportPresetExtras(_ layout: Bartender7Layout) {
        spacers.report(for: layout.name, into: &report)
        if layout.unsupportedGroups {
            report.notImported(.groups, .init(id: "\(layout.name): groups", caption: "\(layout.name): groups"), reason: .unreadable)
        }
        if layout.skippedWidgets {
            report.notImported(.widgets, .init(id: "\(layout.name): widgets", caption: "\(layout.name): widgets"), reason: .widgets)
        }
        if layout.hasPerAppApprovals {
            report.notImported(.compatibility, "\(layout.name): controlCentreAllowedStates", reason: .perPresetApprovals)
        }
        if let target = layout.insertionTarget {
            let subject = Bartender7ImportReport.Subject(id: "\(layout.name): new items placement", caption: "\(layout.name): new items placement")
            if target.beforeKey != nil && snapshot.newItemsPlacement?.anchorIdentifier == nil {
                report.notImported(.layout, subject, reason: .defaultPlacement)
            } else {
                report.imported(.layout, subject)
            }
        }
    }
}
