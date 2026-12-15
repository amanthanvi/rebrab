//
//  ReducedModeHider+Live.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Hides whole apps without reading the menu bar, from a given owner map instead of a walk.
///
/// Hiding needs Rebrab's own mechanism (ADR 0014), so until it lands the hider
/// is unavailable and every apply reports that nothing was hidden.
@MainActor
final class ReducedModeHider {
    var isAvailable: Bool {
        false
    }

    /// Hides exactly these apps. An empty set shows everything.
    @discardableResult
    func apply(hiding bundleIDs: Set<String>) -> Bool {
        _ = Self.input(hiding: bundleIDs)
        return false
    }
}
