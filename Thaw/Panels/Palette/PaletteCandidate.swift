//
//  PaletteCandidate.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Match display names, owner names and identity keys so app-name queries and live AX titles still find items.
@MainActor
final class PaletteCandidate {
    let item: MenuBarItem
    let displayName: String
    let identityKey: String
    let subtitle: String?
    let section: MenuBarSectionName?

    // Opening the list, including recents, doesn't need a search index.
    private(set) lazy var fields = Self.searchFields(name: displayName, owner: subtitle, identifier: identityKey)

    init(item: MenuBarItem, displayName: String, ownerName: String, identityKey: String, section: MenuBarSectionName? = nil) {
        self.item = item
        self.displayName = displayName
        self.identityKey = identityKey
        subtitle = ownerName.isEmpty || ownerName == displayName ? nil : ownerName
        self.section = section
    }

    static func searchFields(name: String, owner: String?, identifier: String) -> SearchFields {
        SearchFields(name, aliases: owner.map { [$0] } ?? [], detail: matchableIdentityKey(identifier))
    }

    /// Exclude untitled AX placeholders such as Item-0 so every nameless child does not match "item".
    nonisolated static func matchableIdentityKey(_ key: String) -> String? {
        guard !key.isEmpty else { return nil }
        let title = key.split(separator: ":").last.map(String.init) ?? key
        guard !MenuBarItemTag.isGenericItemTitle(title) else { return nil }
        return key
    }
}
