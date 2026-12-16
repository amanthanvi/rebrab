//
//  Bartender7Layout.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// One Bartender preset, or Bartender's current layout, as stored.
///
/// Item keys are Bartender's own and run left to right, the order Bartender
/// lists them in. Bartender 7.2.1 keeps two preset formats side by side: the
/// Bartender 5 and 6 style dictionary under ProfileSettings, which it still
/// uses for its Simple layout mode, and its macOS 27 presets under
/// GoldenGateProfiles (and in exported configuration files).
nonisolated struct Bartender7Layout: Equatable {
    nonisolated enum Format: Equatable {
        case legacyProfile
        case preset
    }

    nonisolated struct Group: Equatable {
        /// The group's own key, which stands in the section list where the group sits.
        var key: String
        var title: String?
        var memberKeys: [String]
    }

    nonisolated struct InsertionTarget: Equatable {
        /// visible, hidden or alwaysHidden, which are also Rebrab's section keys.
        var section: String
        var beforeKey: String?
    }

    var id: String
    var name: String
    var format: Format
    var shownKeys: [String] = []
    var hiddenKeys: [String] = []
    var alwaysHiddenKeys: [String] = []
    var groups: [Group] = []
    var skippedWidgets = false
    var unsupportedGroups = false
    var spacers = Bartender7Spacers()
    var insertionTarget: InsertionTarget?
    /// Whether the preset stores Compatibility mode's per-app switches.
    var hasPerAppApprovals = false
    /// Empty for no display rule, nil for a damaged or ambiguous rule.
    var displayIdentifiers: Set<String>? = []
    var createdAt: Date?
    var updatedAt: Date?
}

// MARK: - Reading

nonisolated extension Bartender7Layout {
    static let activeProfileKey = "activeProfile"

    /// Apple property lists and JSON exporters can spell the same UUID with different casing.
    static func presetID(_ value: String) -> String {
        UUID(uuidString: value)?.uuidString ?? value
    }

    /// The most groups read from one preset.
    static let maxGroups = 100

    /// The Bartender 5 and 6 style presets. Each value of ProfileSettings is
    /// one preset; activeProfile is the one in use.
    static func legacyProfiles(from profileSettings: Any?) -> [Self] {
        guard let settings = Bartender7Values.dictionary(profileSettings) else { return [] }
        // The active profile first, then the rest in a stable order.
        // One more than an import may hold, so the cap is still reported.
        let others = settings.keys.filter { $0 != activeProfileKey }.sorted().prefix(ProfileImportPolicy.maxEntries + 1)
        let ordered = (settings[activeProfileKey] == nil ? [] : [activeProfileKey]) + others
        return ordered.compactMap { key in
            Bartender7Values.dictionary(settings[key]).map { legacyProfile(key: key, $0) }
        }
    }

    private static func legacyProfile(key: String, _ stored: [String: Any]) -> Self {
        let name = Bartender7Values.string(stored["name"]) ?? Bartender7Values.string(stored["description"]) ?? key
        var layout = Self(id: key, name: name, format: .legacyProfile)
        layout.shownKeys = Bartender7Values.strings(stored["Show"])
        layout.hiddenKeys = Bartender7Values.strings(stored["Hide"])
        layout.alwaysHiddenKeys = Bartender7Values.strings(stored["AlwaysHide"])
        layout.spacers.readLegacy(stored, keys: layout.shownKeys + layout.hiddenKeys + layout.alwaysHiddenKeys)
        layout.readGroupsAndWidgets(stored)
        layout.insertionTarget = markedInsertionTarget(layout)
        return layout
    }

    private mutating func readGroupsAndWidgets(_ stored: [String: Any]) {
        let titles = Bartender7Values.dictionary(stored["subItemTitles"]) ?? [:]
        let members = Bartender7Values.dictionary(stored["subItemItems"])
        let keys = members?.keys.sorted() ?? []
        groups = keys.prefix(Self.maxGroups).map { key in
            Group(key: key, title: Bartender7Values.string(titles[key]), memberKeys: Bartender7Values.strings(members?[key]))
        }
        unsupportedGroups = keys.count > Self.maxGroups || (stored["subItemItems"] != nil && members == nil)
            || Self.hasRecords(stored["groups"])
        skippedWidgets = stored.keys.contains { $0.localizedCaseInsensitiveContains("widget") && Self.hasRecords(stored[$0]) }
    }

    private static func hasRecords(_ raw: Any?) -> Bool {
        guard let raw else { return false }
        if let list = Bartender7Values.array(raw) { return !list.isEmpty }
        if let map = Bartender7Values.dictionary(raw) { return !map.isEmpty }
        return true
    }

    /// Where an older preset's new-items marker sits: its section, and the
    /// item right of it, which new items land before.
    private static func markedInsertionTarget(_ layout: Self) -> InsertionTarget? {
        for (section, keys) in [("visible", layout.shownKeys), ("hidden", layout.hiddenKeys), ("alwaysHidden", layout.alwaysHiddenKeys)] {
            guard let index = keys.firstIndex(where: { Bartender7ItemKey.parse($0, knownBundleIDs: []).isNewItemsMarker }) else { continue }
            let next = keys[(index + 1)...].first { key in
                if case .marker = Bartender7ItemKey.parse(key, knownBundleIDs: []) { return false }
                return true
            }
            return InsertionTarget(section: section, beforeKey: next)
        }
        return nil
    }

    /// The macOS 27 presets: a JSON array in GoldenGateProfiles, or the
    /// profiles array of an exported configuration file.
    static func presets(from value: Any?) -> [Self] {
        (Bartender7Values.array(value) ?? []).compactMap { element in
            Bartender7Values.dictionary(element).flatMap(preset)
        }
    }

    private static func preset(_ stored: [String: Any]) -> Self? {
        guard let id = Bartender7Values.string(stored["id"]) else { return nil }
        var layout = Self(id: presetID(id), name: Bartender7Values.string(stored["name"]) ?? id, format: .preset)
        layout.hiddenKeys = Bartender7Values.strings(stored["hiddenItemOrderKeys"])
        layout.alwaysHiddenKeys = Bartender7Values.strings(stored["alwaysHiddenItemOrderKeys"])
        let concealed = Set(layout.hiddenKeys + layout.alwaysHiddenKeys)
        layout.shownKeys = shownOrder(stored).filter { !concealed.contains($0) }
        var spacers = Bartender7Spacers()
        spacers.readPortable(stored["spacers"], layout: &layout)
        layout.spacers = spacers
        layout.readGroupsAndWidgets(stored)
        layout.insertionTarget = Bartender7Values.dictionary(stored["insertionTarget"]).flatMap(insertionTarget)
        layout.hasPerAppApprovals = !(Bartender7Values.dictionary(stored["controlCentreAllowedStates"]) ?? [:]).isEmpty
        layout.displayIdentifiers = automaticDisplays(stored["automaticDisplayIdentifiers"])
        layout.createdAt = Bartender7Values.date(stored["createdAt"])
        layout.updatedAt = Bartender7Values.date(stored["updatedAt"])
        return layout
    }

    /// Never turn a damaged combination into a valid rule for fewer displays.
    private static func automaticDisplays(_ value: Any?) -> Set<String>? {
        guard let value else { return [] }
        guard let raw = Bartender7Values.array(value), raw.count <= ProfileSettingsBounds.displayLimit else { return nil }
        var identifiers = Set<String>()
        for item in raw {
            guard let text = Bartender7Values.string(item), let id = UUID(uuidString: text),
                  identifiers.insert(id.uuidString).inserted else { return nil }
        }
        return identifiers
    }

    /// The preset's own Shown order when it has one; otherwise the order the
    /// MenuBarAgent table gives, whose values count points from the trailing
    /// edge, so larger values sit further left.
    private static func shownOrder(_ stored: [String: Any]) -> [String] {
        let explicit = Bartender7Values.strings(stored["shownItemOrderKeys"])
        if !explicit.isEmpty {
            return explicit
        }
        let order = Bartender7Values.strings(stored["menuBarAgentOrder"])
        if !order.isEmpty {
            return order
        }
        let positions = Bartender7Values.dictionary(stored["menuBarAgentPositions"]) ?? [:]
        var ranked = [(key: String, position: Double)]()
        for (key, value) in positions {
            if let position = Bartender7Values.double(value) {
                ranked.append((key, position))
            }
        }
        ranked.sort { lhs, rhs in
            lhs.position == rhs.position ? lhs.key < rhs.key : lhs.position > rhs.position
        }
        return ranked.map(\.key)
    }

    private static func insertionTarget(_ stored: [String: Any]) -> InsertionTarget? {
        let section = Bartender7Values.string(stored["section"])
            ?? Bartender7Values.dictionary(stored["section"])?.keys.first
        guard let section, ["visible", "hidden", "alwaysHidden"].contains(section) else { return nil }
        return InsertionTarget(section: section, beforeKey: Bartender7Values.string(stored["beforeKey"]))
    }

    /// Bartender's current layout when no preset holds it: the local hidden
    /// and always-hidden orders, plus the Shown items of the legacy active profile.
    static func currentLayout(domain: [String: Any], legacyActive: Self?) -> Self? {
        let hidden = Bartender7Values.strings(domain["GoldenGateHiddenItemOrderKeys"])
        let alwaysHidden = Bartender7Values.strings(domain["GoldenGateAlwaysHiddenItemOrderKeys"])
        guard !hidden.isEmpty || !alwaysHidden.isEmpty else { return nil }
        var layout = legacyActive ?? Self(id: "current", name: "Bartender", format: .preset)
        if Bartender7Values.array(domain["GoldenGateHiddenItemOrderKeys"]) != nil {
            layout.hiddenKeys = hidden
        }
        if Bartender7Values.array(domain["GoldenGateAlwaysHiddenItemOrderKeys"]) != nil {
            layout.alwaysHiddenKeys = alwaysHidden
        }
        let concealed = Set(layout.hiddenKeys + layout.alwaysHiddenKeys)
        layout.shownKeys.removeAll { concealed.contains($0) }
        layout.insertionTarget = markedInsertionTarget(layout)
        return layout
    }
}
