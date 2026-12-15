//
//  MenuBarChevronProbeProvider.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// The overflow-chevron hit-test the item provider and the cover both use.
///
/// Callers use readOverflowChevrons(in:), which tells a strip that was swept
/// and holds no chevron from one the sweep never finished reading.
nonisolated enum MenuBarChevronProbeProvider {
    static let current: any MenuBarChevronProbing = UnavailableChevronProbe()
}
