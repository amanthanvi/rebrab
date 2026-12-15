//
//  MenuBarBackendProvider.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Supplies the menu-bar policy backend.
///
/// Callers reference this seam widely, so it stays even with one backend.
/// Until Rebrab's own section controller lands it is the unavailable stub.
nonisolated enum MenuBarBackendProvider {
    static let current: any MenuBarBackend = RebrabMenuBarBackend()
}
