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
    static let enableExperimentalOverflowPrevention = false
    static let alwaysUseAppIconForMenuBarItems = false
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's overflow settings.
    static var layoutRegistrations: [Key: Any] {
        [
            .enableMenuBarItemOverflow: DefaultValue.enableMenuBarItemOverflow,
            .enableExperimentalOverflowPrevention: DefaultValue.enableExperimentalOverflowPrevention,
            .alwaysUseAppIconForMenuBarItems: DefaultValue.alwaysUseAppIconForMenuBarItems,
        ]
    }
}
