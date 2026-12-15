//
//  MenuBarItemManager+SectionOrderOverride.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

extension MenuBarItemManager {
    /// The order a section apply writes for section: the pass's override for that section, any section (a reveal's mirrored
    /// bar order, a pane edit's committed order, Organize's target), or else the controller's recorded order.
    nonisolated static func orderToApply(
        _ section: MenuBarSection.Name,
        override: [MenuBarSection.Name: [String]],
        recorded: [MenuBarSection.Name: [String]]
    ) -> [String] {
        override[section] ?? recorded[section] ?? []
    }

    /// The order a section apply writes, kept to the items in section (DeepSeek, #141 round 3): orderToApply, filtered by
    /// each item's section as the controller gives it.
    nonisolated static func sectionOrder(
        _ section: MenuBarSection.Name,
        override: [MenuBarSection.Name: [String]],
        recorded: [MenuBarSection.Name: [String]],
        sectionOf: (String) -> MenuBarSection.Name?
    ) -> [String] {
        orderToApply(section, override: override, recorded: recorded).filter { sectionOf($0) == section }
    }
}
