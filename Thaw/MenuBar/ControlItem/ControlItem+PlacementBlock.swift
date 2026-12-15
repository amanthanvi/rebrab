//
//  ControlItem+PlacementBlock.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

extension ControlItem {
    /// The block for what Control Center's switch reads. Pure, so the rule is
    /// testable without the app list. Moved out of ControlItem.swift, which may not grow.
    static nonisolated func placementBlock(systemAllowsThaw: Bool?) -> PlacementBlock {
        systemAllowsThaw == false ? .deniedBySystem : .unknown
    }
}
