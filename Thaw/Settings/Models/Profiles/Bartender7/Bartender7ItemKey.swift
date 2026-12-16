//
//  Bartender7ItemKey.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// One menu bar item as Bartender 7 names it, translated to Rebrab's naming.
///
/// Bartender 7.2.1 writes item names in two families. The older one, kept in
/// its Bartender 5 and 6 style presets, joins the owning bundle identifier and
/// the item's autosave name with a hyphen. The newer one, used by its macOS 27
/// presets and caches, is a tagged, colon-separated key whose first field says
/// what the rest holds: an accessibility identifier, a label, a slot number, or
/// a MenuBarAgent preference key.
nonisolated enum Bartender7ItemKey: Equatable {
    /// An item Rebrab can name: a bundle identifier and the item's title.
    case item(namespace: String, title: String)
    /// An item Bartender names only by its app, such as a slot number.
    case app(bundleID: String)
    /// One of Bartender's own items: its icon, a section anchor, or a placeholder.
    case bartender
    /// A Bartender spacer or gap.
    case spacer
    /// A Bartender item group.
    case group(String)
    /// A placeholder in an older preset's section list: special.AllOtherItems or
    /// special.NewItems mark where items not listed elsewhere land, and
    /// special.KeepAlreadyThereItems leaves them where macOS puts them.
    case marker(String)
    /// An older-family key whose app is not known. Its hyphen could split it
    /// several ways, and a guess would name an item that never matches.
    case unknownApp
    /// A key this importer cannot read.
    case unreadable

    /// The markers that say new and unlisted items land at their place in the list.
    static let newItemsMarkers: Set<String> = ["special.AllOtherItems", "special.NewItems"]

    var isNewItemsMarker: Bool {
        if case let .marker(name) = self { Self.newItemsMarkers.contains(name) } else { false }
    }

    /// Bartender's bundle identifiers start with this.
    static let bartenderBundlePrefix = "com.surteesstudios."

    static let hostBundleIDs: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        SharedConstants.menuBarHostingBundleID,
    ]

    /// The identifier Rebrab stores for this item in a profile's section order, or nil.
    var rebrabIdentifier: String? {
        guard case let .item(namespace, title) = self else { return nil }
        return MenuBarItemTag.canonicalPersistentIdentifier(Self.rebrabNamespaced(namespace: namespace, title: title))
    }

    var bundleID: String? {
        switch self {
        case let .item(namespace, _): namespace
        case let .app(bundleID): bundleID
        case .bartender, .spacer, .group, .marker, .unknownApp, .unreadable: nil
        }
    }

    /// Reads a key of either family. knownBundleIDs settles where a hyphenated
    /// key splits, because bundle identifiers and autosave names may both hold hyphens.
    static func parse(_ raw: String, knownBundleIDs: Set<String>) -> Self {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.unicodeScalars.prefix(513).count <= 512 else { return .unreadable }
        if key.hasPrefix(bartenderBundlePrefix) || key.hasPrefix("special.GapItem") || key.hasPrefix("special.SubItem") {
            return parseBartenderOwned(key)
        }
        if key.hasPrefix("special.") {
            return .marker(key)
        }
        if let tagged = parseTagged(key) {
            return tagged
        }
        return parseHyphenated(key, knownBundleIDs: knownBundleIDs)
    }

    private static func parseBartenderOwned(_ key: String) -> Self {
        if key.contains("special.GapItem") || key.contains("GoldenGateSpacer") {
            return .spacer
        }
        if let range = key.range(of: "special.SubItem") {
            return .group(String(key[range.lowerBound...]))
        }
        return .bartender
    }

    /// The colon-separated family: status:, axid:, label:, item:, slot:,
    /// sourcelabel:, sourceapp: and module:.
    private static func parseTagged(_ key: String) -> Self? {
        guard let colon = key.firstIndex(of: ":") else { return nil }
        let tag = String(key[..<colon])
        let rest = String(key[key.index(after: colon)...])
        switch tag {
        case "status":
            return parseStatus(rest)
        case "axid", "label":
            // owner:source:value, where owner is the host and source the app.
            let fields = rest.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3 else { return .unreadable }
            return named(fields[1], fields[2])
        case "item", "sourcelabel":
            let fields = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 2 else { return .unreadable }
            return named(fields[0], dropTrailingIndex(fields[1], when: tag == "item"))
        case "slot", "sourceapp":
            let bundleID = String(rest.prefix { $0 != ":" })
            return bundleID.isEmpty ? .unreadable : .app(bundleID: bundleID)
        case "module":
            return rest.isEmpty ? .unreadable : named(SharedConstants.menuBarHostingBundleID, rest)
        case "tahoe", "unresolved-window", "plist":
            return .unreadable
        default:
            return nil
        }
    }

    /// MenuBarAgent's own preference keys: status:<bundle>::<autosave name>.
    private static func parseStatus(_ rest: String) -> Self {
        guard let range = rest.range(of: "::") else {
            return rest.isEmpty ? .unreadable : .app(bundleID: rest)
        }
        let bundleID = String(rest[..<range.lowerBound])
        let name = String(rest[range.upperBound...])
        guard !bundleID.isEmpty else { return .unreadable }
        return name.isEmpty ? .app(bundleID: bundleID) : named(bundleID, name)
    }

    /// The older family, <bundle>-<autosave name>. The longest known bundle
    /// identifier wins; without one the key is not guessed at.
    private static func parseHyphenated(_ key: String, knownBundleIDs: Set<String>) -> Self {
        let candidates = bundleIDCandidates(in: key)
        guard !candidates.isEmpty else { return .unreadable }
        guard let bundleID = candidates.last(where: { knownBundleIDs.contains($0) || hostBundleIDs.contains($0) }) else {
            return .unknownApp
        }
        let title = String(key.dropFirst(bundleID.count + 1))
        return title.isEmpty ? .unreadable : named(bundleID, title)
    }

    /// Every way an older-family key could split into a bundle identifier,
    /// shortest first: each prefix that ends before a hyphen and holds a dot.
    static func bundleIDCandidates(in key: String) -> [String] {
        // The installed-app lookup runs before parse. Bound work here too, before copying prefixes.
        guard key.unicodeScalars.prefix(513).count <= 512, !key.hasPrefix(bartenderBundlePrefix),
              !key.hasPrefix("special."), !key.contains(":") else { return [] }
        let splits = key.indices.filter { key[$0] == "-" }
        guard splits.count <= 32 else { return [] }
        return splits.compactMap { index in
            let prefix = String(key[..<index])
            return Bartender7Values.isBundleID(prefix) ? prefix : nil
        }
    }

    private static func named(_ namespace: String, _ title: String) -> Self {
        guard !namespace.isEmpty, !title.isEmpty else { return .unreadable }
        if namespace.hasPrefix(bartenderBundlePrefix) {
            return parseBartenderOwned(title)
        }
        return .item(namespace: namespace, title: title)
    }

    /// The item: family ends in Bartender's own position counter, not an instance index.
    private static func dropTrailingIndex(_ title: String, when isItemKey: Bool) -> String {
        guard isItemKey, let colon = title.lastIndex(of: ":"), Int(title[title.index(after: colon)...]) != nil else {
            return title
        }
        return String(title[..<colon])
    }

    /// Apple's modules live in MenuBarAgent on macOS 27 under their menu-extra
    /// names, whichever host Bartender filed them under.
    private static func rebrabNamespaced(namespace: String, title: String) -> String {
        guard hostBundleIDs.contains(namespace),
              let module = SystemMenuBarModuleCatalog.module(matching: title)
        else {
            return "\(namespace):\(title)"
        }
        let menuExtraTitle = module.controlCenterMenuExtraTitle
            ?? module.titleAliases.sorted().first { $0.hasPrefix("com.apple.menuextra.") }
        guard let menuExtraTitle else { return "\(namespace):\(title)" }
        return "\(SharedConstants.menuBarHostingBundleID):\(menuExtraTitle)"
    }
}
