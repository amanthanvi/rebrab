//
//  SearchEmptyStates.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import ThawUI

extension ThawEmptyState {
    /// A query that matches nothing, with a way to start over.
    static func noSearchMatches(clear: @escaping () -> Void) -> ThawEmptyState {
        ThawEmptyState(
            systemImage: "magnifyingglass",
            title: "No items match",
            caption: "Try a shorter or broader term.",
            actionTitle: "Clear Search",
            action: clear
        )
    }

    /// A query that matches nothing in a notch module's search.
    static func noScopeMatches(clear: @escaping () -> Void) -> ThawEmptyState {
        ThawEmptyState(
            systemImage: "magnifyingglass",
            title: "Nothing matches",
            caption: "Try other words. Escape goes back to your menu bar items.",
            actionTitle: "Clear Search",
            action: clear
        )
    }
}
