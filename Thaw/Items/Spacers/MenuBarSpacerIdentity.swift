//
//  MenuBarSpacerIdentity.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Identifies a spacer by its owner and saved descriptor. A borrowed title is not proof of ownership.
nonisolated enum MenuBarSpacerIdentity {
    static let autosavePrefix = "Thaw.Spacer."
    static let legacyAutosavePrefix = "Thaw.ControlItem.Spacer."

    private static let savedOwners: Set<String> = [
        "com.amanthanvi.rebrab", "com.amanthanvi.rebrab.dev", "com.amanthanvi.rebrab-test",
        "com.stonerl.Thaw", "com.stonerl.Thaw.debug",
    ]

    static func matches(_ tag: MenuBarItemTag) -> Bool {
        ThawMenuBarIdentity.owns(bundleIdentifier: tag.namespace.bundleIdentifier)
            && tag.instanceIndex == 0
            && currentID(in: tag.title).map { storedIDs().contains($0) } == true
    }

    static func currentID(for identifier: String, knownIDs: Set<UUID>) -> UUID? {
        guard let parts = MenuBarItemTag.persistentIdentifierParts(identifier),
              ThawMenuBarIdentity.owns(bundleIdentifier: parts.namespace),
              let id = currentID(in: parts.title), knownIDs.contains(id)
        else { return nil }
        return id
    }

    static func currentID(in title: String) -> UUID? {
        identifier(in: title, prefix: autosavePrefix)
    }

    static func legacyID(in title: String) -> UUID? {
        identifier(in: title, prefix: legacyAutosavePrefix)
    }

    /// Matches aliases in imported profiles and backups against local descriptors.
    static func savedID(for identifier: String, knownIDs: Set<UUID>) -> UUID? {
        guard let parts = MenuBarItemTag.persistentIdentifierParts(identifier),
              ThawMenuBarIdentity.owns(bundleIdentifier: parts.namespace) || savedOwners.contains(parts.namespace),
              let id = currentID(in: parts.title) ?? legacyID(in: parts.title),
              knownIDs.contains(id)
        else { return nil }
        return id
    }

    static func isLegacyAlias(_ identifier: String, knownIDs: Set<UUID>) -> Bool {
        guard let parts = MenuBarItemTag.persistentIdentifierParts(identifier), parts.title.hasPrefix(legacyAutosavePrefix) else { return false }
        return savedID(for: identifier, knownIDs: knownIDs) != nil
    }

    static func storedSpacer(for tag: MenuBarItemTag) -> MenuBarSpacer? {
        guard tag.isThawOwnedNamespace, tag.instanceIndex == 0, let id = currentID(in: tag.title),
              let data = Defaults.data(forKey: .menuBarSpacers),
              let descriptors = try? JSONDecoder().decode([MenuBarSpacer].self, from: data)
        else { return nil }
        return descriptors.first { $0.id == id }
    }

    private static func identifier(in title: String, prefix: String) -> UUID? {
        guard title.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(title.dropFirst(prefix.count)))
    }

    static func storedIDs() -> Set<UUID> {
        guard let data = Defaults.data(forKey: .menuBarSpacers),
              let spacers = try? JSONDecoder().decode([MenuBarSpacer].self, from: data)
        else { return [] }
        return Set(spacers.map(\.id))
    }
}
