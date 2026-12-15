//
//  Bartender7Compatibility.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The values Bartender's Compatibility mode found before it changed anything.
///
/// Compatibility mode hides apps by flipping their Allow in the Menu Bar switch,
/// the isAllowed field of Control Center's trackedApplications list. Before each
/// change Bartender records the switch's original state, in its preferences
/// (GoldenGateCompatibilityOriginalAllowedStates for apps,
/// GoldenGateCompatibilitySystemItemOriginals for Apple's own items,
/// GoldenGateMenuBarAgentOriginalPositions for positions) and as backup files in
/// Application Support/Bartender 7/Compatibility Backups. ADR 0014 has Rebrab
/// treat these as the original values, so restoring after Rebrab never brings
/// back a state Bartender made.
nonisolated struct Bartender7Compatibility: Equatable {
    /// The original Allow in the Menu Bar switch by bundle identifier.
    var originalAllowedStates: [String: Bool] = [:]
    /// The original value of Apple items' visibility preference, by Bartender's
    /// name for the item. Nil means the preference was unset, so a restore
    /// deletes the value Bartender wrote instead of keeping it.
    var originalSystemItemValues: [String: Int?] = [:]
    /// The original MenuBarAgent positions by preference key.
    var originalPositions: [String: Double] = [:]

    static let keys: Set<String> = [
        "GoldenGateCompatibilityOriginalAllowedStates",
        "GoldenGateCompatibilitySystemItemOriginals",
        "GoldenGateMenuBarAgentOriginalPositions",
    ]

    var isEmpty: Bool {
        originalAllowedStates.isEmpty && originalSystemItemValues.isEmpty && originalPositions.isEmpty
    }

    /// The journal in the preferences wins over backup files, and among backup
    /// files the oldest wins, because it was written before the others.
    /// backups must be ordered oldest first.
    init(domain: [String: Any], backups: [Data]) {
        for (bundleID, value) in Bartender7Values.dictionary(domain["GoldenGateCompatibilityOriginalAllowedStates"]) ?? [:] {
            if let allowed = Bartender7Values.bool(value) {
                originalAllowedStates[bundleID] = allowed
            }
        }
        for (item, value) in (Bartender7Values.dictionary(domain["GoldenGateCompatibilitySystemItemOriginals"]) ?? [:]).prefix(Bartender7Values.maxListCount) {
            if let original = Self.systemItemOriginal(value) {
                originalSystemItemValues[item] = .some(original)
            }
        }
        for (key, value) in Bartender7Values.dictionary(domain["GoldenGateMenuBarAgentOriginalPositions"]) ?? [:] {
            if let position = Bartender7Values.double(value) {
                originalPositions[key] = position
            }
        }
        for backup in backups {
            for (bundleID, allowed) in Self.allowedStates(inBackup: backup) where originalAllowedStates[bundleID] == nil {
                originalAllowedStates[bundleID] = allowed
            }
        }
    }

    /// One recorded original: {"value": n}, where a missing or null value means
    /// the preference was unset. Nil when the record can't be read at all.
    private static func systemItemOriginal(_ value: Any) -> Int?? {
        guard let wrapped = Bartender7Values.dictionary(value) else {
            return Bartender7Values.int(value).map { .some($0) }
        }
        let stored = wrapped["value"]
        if stored == nil || stored is NSNull {
            return .some(nil)
        }
        return Bartender7Values.int(stored).map { .some($0) }
    }

    /// The isAllowed switches in one backup: a property list that is Control
    /// Center's preferences, or just its trackedApplications value. That value
    /// is Data holding a binary property list, a flat list alternating app keys
    /// ({"bundle": {"_0": id}}) and app records ({"isAllowed": Bool, ...}).
    static func allowedStates(inBackup data: Data) -> [String: Bool] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [:] }
        let tracked = (root as? [String: Any])?["trackedApplications"] ?? root
        return allowedStates(inTrackedApplications: tracked)
    }

    static func allowedStates(inTrackedApplications value: Any) -> [String: Bool] {
        let list: [Any]? = if let data = value as? Data {
            (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [Any]
        } else {
            value as? [Any]
        }
        guard let list, list.count.isMultiple(of: 2) else { return [:] }
        var states = [String: Bool]()
        for index in stride(from: 0, to: list.count, by: 2) {
            guard let bundleID = bundleID(inTrackedKey: list[index]),
                  let allowed = Bartender7Values.bool((list[index + 1] as? [String: Any])?["isAllowed"])
            else { continue }
            states[bundleID] = allowed
        }
        return states
    }

    private static func bundleID(inTrackedKey key: Any) -> String? {
        guard let bundle = (key as? [String: Any])?["bundle"] else { return nil }
        if let wrapped = bundle as? [String: Any] {
            return Bartender7Values.string(wrapped["_0"])
        }
        return Bartender7Values.string(bundle)
    }
}
