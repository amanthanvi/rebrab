//
//  NewIconSectionFollower.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Observation

/// Which new icons join their app's hidden ones, and where an app's first icon
/// goes. macOS 27 hides per app, so a new icon left in Visible would bring a
/// fully hidden app back onto the bar.
nonisolated struct NewIconArrivals {
    /// An app that rewrites an icon's title looks like a stream of new icons;
    /// past this many in one session it is left alone.
    static let placementsPerApp = 3

    private(set) var seen: Set<String>
    private var placed: [String: Int] = [:]

    init(seen: Set<String>) {
        self.seen = Set(seen.map(MenuBarItemTag.canonicalPersistentIdentifier))
    }

    /// What is already there, or nil while the inventory has published nothing: an empty
    /// first read (Rebrab's own icon not found yet, say) would make every icon on the bar new.
    static func baseline(current: [String], known: Set<String>, saved: [String]) -> NewIconArrivals? {
        guard !current.isEmpty else { return nil }
        return NewIconArrivals(seen: known.union(saved).union(current))
    }

    /// The order-table keys a baseline is taken against, or nil when the table can't be read (or reads empty).
    /// An unreadable table proves nothing about what is new, so nothing is placed until a read succeeds.
    static func baselineKeys(readable: Bool, keys: Set<String>) -> Set<String>? {
        readable && !keys.isEmpty ? keys : nil
    }

    /// dropPreexisting against the baseline keys; without them every placement counts as there before.
    static func dropPreexisting(
        _ placements: [Placement],
        keysAtBaseline: Set<String>?,
        wasThere: (Placement, Set<String>) -> Bool
    ) -> (new: [Placement], preexisting: [String]) {
        guard let keysAtBaseline else { return ([], placements.map(\.identifier)) }
        return dropPreexisting(placements) { wasThere($0, keysAtBaseline) }
    }

    /// The placements for icons that are really new, and the identifiers of those that were there before.
    static func dropPreexisting(
        _ placements: [Placement],
        wasThere: (Placement) -> Bool
    ) -> (new: [Placement], preexisting: [String]) {
        var new: [Placement] = []
        var preexisting: [String] = []
        for placement in placements {
            if wasThere(placement) { preexisting.append(placement.identifier) } else { new.append(placement) }
        }
        return (new, preexisting)
    }

    /// Whether placement's icon was on the bar before Rebrab listed it (late, from macOS's overflow, say):
    /// its order-table key was there when the baseline was taken, or, for an app's first icon, the table
    /// already had keys under the app's bundle ID or executable name (MenuBarAgent keys an app outside
    /// /Applications, and some inside it, by executable name). key and executable are nil when unknown.
    static func wasThere(
        _ placement: Placement,
        key: String?,
        executable: String?,
        keysAtBaseline: Set<String>
    ) -> Bool {
        if let key, keysAtBaseline.contains(key) { return true }
        guard placement.isNewApp, let app = app(of: placement.identifier) else { return false }
        let locations = Set(keysAtBaseline.compactMap(location(ofKey:)))
        return locations.contains(app) || executable.map(locations.contains) == true
    }

    /// The location of a status:<location>::<name> key: a bundle ID or an executable name.
    static func location(ofKey key: String) -> String? {
        guard key.hasPrefix("status:"), let separator = key.range(of: "::") else { return nil }
        let location = key[key.index(key.startIndex, offsetBy: "status:".count) ..< separator.lowerBound]
        return location.isEmpty ? nil : String(location)
    }

    /// One icon to place. isNewApp is true when its app had no icons before,
    /// so it also takes the New Items placeholder's position in the section.
    struct Placement: Equatable, Codable {
        let identifier: String
        let section: MenuBarSectionName
        let isNewApp: Bool
    }

    /// Placements for the unseen icons in current. An icon joins the hidden section
    /// all its app's other icons share; a new app's first icon goes to the New Items
    /// section, and in Visible only when placesNewAppsInVisible (Rebrab's controller puts
    /// it at the marker there too, MB-SEC-041). Everything in current counts as seen afterwards.
    mutating func placements(
        current: [String],
        saved: [String],
        authored: (String) -> MenuBarSectionName,
        newItemsSection: MenuBarSectionName = .visible,
        placesNewAppsInVisible: Bool = false
    ) -> [Placement] {
        let current = MenuBarItemTag.canonicalPersistentIdentifiers(current)
        let arrivals = current.filter { !seen.contains($0) }
        guard !arrivals.isEmpty else { return [] }
        let known = Set(current).union(MenuBarItemTag.canonicalPersistentIdentifiers(saved)).subtracting(arrivals)
        seen.formUnion(arrivals)
        // Only an app's first icon is its first, though its others arrive in the same batch (#152 round 1, item 1).
        var firstIconOf = Set<String>()
        return arrivals.compactMap { arrival in
            // A stand-in is placed by its launcher, in the slot of the original it replaces.
            guard let app = Self.app(of: arrival), !SharedConstants.isAppleBundleIdentifier(app), !SystemExtraStandIn.owns(bundleIdentifier: app)
            else { return nil }
            let appIcons = known.filter { Self.app(of: $0) == app }
            // A new app's icon goes where Layout's New Items placeholder says. On macOS 27
            // the cache's own check for new items reads divider frames that are zero-width.
            let sections = appIcons.isEmpty ? [newItemsSection] : Set(appIcons.map(authored))
            let isFirstIcon = appIcons.isEmpty && firstIconOf.insert(app).inserted
            // A later icon of a new app joins the section its first icon took, and is only assigned.
            guard sections.count == 1, let section = sections.first,
                  section != .visible || (isFirstIcon && placesNewAppsInVisible),
                  placed[app, default: 0] < Self.placementsPerApp
            else { return nil }
            placed[app, default: 0] += 1
            return Placement(identifier: arrival, section: section, isNewApp: isFirstIcon)
        }
    }

    /// The section's order without identifier in any spelling: the list the New Items slot's index counts.
    static func others(than identifier: String, in order: [String]) -> [String] {
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        return order.filter { MenuBarItemTag.canonicalPersistentIdentifier($0) != canonical }
    }

    /// others with identifier at index, the New Items placeholder's slot.
    static func order(placing identifier: String, among others: [String], at index: Int) -> [String] {
        var order = others
        order.insert(identifier, at: index.clamped(min: 0, max: others.count))
        return order
    }

    /// The bundle ID in front of an identifier's first colon.
    private static func app(of identifier: String) -> String? {
        MenuBarItemTag.persistentIdentifierParts(identifier)?.namespace
    }
}
