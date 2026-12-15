//
//  Defaults+ThawBar.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

nonisolated extension Defaults.DefaultValue {
    static let lockThawBarPosition = true
    static let openHiddenItemsInMenuBar = false
    static let useThawBar = false
    static let useThawBarOnlyOnNotchedDisplay = false
    static let thawBarLocation: ThawBarLocation = .dynamic
    static let thawBarLocationOnHotkey = false
    /// Off: the Rebrab Bar draws each item's own picture only (MB-SB-017).
    static let showAppIconsInThawBar = false
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's Rebrab Bar settings.
    static var thawBarRegistrations: [Key: Any] {
        [
            .lockThawBarPosition: DefaultValue.lockThawBarPosition,
            .openHiddenItemsInMenuBar: DefaultValue.openHiddenItemsInMenuBar,
            .showAppIconsInThawBar: DefaultValue.showAppIconsInThawBar,
            .useThawBar: DefaultValue.useThawBar,
            .useThawBarOnlyOnNotchedDisplay: DefaultValue.useThawBarOnlyOnNotchedDisplay,
            .thawBarLocation: DefaultValue.thawBarLocation.rawValue,
            .thawBarLocationOnHotkey: DefaultValue.thawBarLocationOnHotkey,
        ]
    }
}
