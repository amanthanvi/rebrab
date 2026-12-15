//
//  Defaults+Search.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

nonisolated extension Defaults.DefaultValue {
    static let rememberSearchQuery = false
    /// The bar under the search list with Settings, Remember last search and
    /// the Rename, Actions and Return hints.
    static let showSearchShortcutBar = true
    /// The search panel's layout.
    static let menuBarSearchPresentation = SearchPresentation.extended
    /// Where the search panel opens: where it always has.
    static let menuBarSearchPlacement = SearchPanelPlacement.centered
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's search settings.
    static var searchRegistrations: [Key: Any] {
        [
            .rememberSearchQuery: DefaultValue.rememberSearchQuery,
            .showSearchShortcutBar: DefaultValue.showSearchShortcutBar,
            .menuBarSearchPresentation: DefaultValue.menuBarSearchPresentation.rawValue,
            .menuBarSearchPlacement: DefaultValue.menuBarSearchPlacement.rawValue,
        ]
    }
}
