//
//  Defaults+Layout.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Layout's overflow settings (Layout › Overflow and previews).
nonisolated extension Defaults.DefaultValue {
    static let enableMenuBarItemOverflow = false
    static let makeRoomForOverflow = true
    static let enableExperimentalOverflowPrevention = false
    static let alwaysUseAppIconForMenuBarItems = false
    static let showAppIconsInLayout = false
    static let requireOptionForSpacerEdit = false
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's overflow settings.
    static var layoutRegistrations: [Key: Any] {
        [
            .enableMenuBarItemOverflow: DefaultValue.enableMenuBarItemOverflow,
            .automaticOverflow: DefaultValue.enableMenuBarItemOverflow,
            .makeRoomForOverflow: DefaultValue.makeRoomForOverflow,
            .enableExperimentalOverflowPrevention: DefaultValue.enableExperimentalOverflowPrevention,
            .alwaysUseAppIconForMenuBarItems: DefaultValue.alwaysUseAppIconForMenuBarItems,
            .showAppIconsInLayout: DefaultValue.showAppIconsInLayout,
            .requireOptionForSpacerEdit: DefaultValue.requireOptionForSpacerEdit,
        ]
    }
}
