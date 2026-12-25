//
//  Defaults+Reveal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// When the hidden sections show and hide again.
nonisolated extension Defaults.DefaultValue {
    static let showOnClick = true
    static let showOnHover = false
    /// Not registered: MigrationManager writes it at the first launch that finds none.
    static let hoverArea: HoverRevealArea = .icon
    static let showOnScroll = true
    static let autoRehide = true
    static let rehideStrategy: RehideStrategy = .smart
    static let rehideInterval: TimeInterval = 15
    static let hideApplicationMenus = true
    static let showOnHoverDelay: TimeInterval = 0.2
    static let tempShowInterval: TimeInterval = 15
    static let tooltipDelay: TimeInterval = 0.5
    static let showMenuBarTooltips = false
    static let iconRefreshInterval: TimeInterval = 0.25
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's reveal and rehide settings.
    static var revealRegistrations: [Key: Any] {
        [
            .showOnClick: DefaultValue.showOnClick,
            .showOnHover: DefaultValue.showOnHover,
            .showOnScroll: DefaultValue.showOnScroll,
            .autoRehide: DefaultValue.autoRehide,
            .rehideStrategy: DefaultValue.rehideStrategy.rawValue,
            .rehideInterval: DefaultValue.rehideInterval,
            .hideApplicationMenus: DefaultValue.hideApplicationMenus,
            .showOnHoverDelay: DefaultValue.showOnHoverDelay,
            .tempShowInterval: DefaultValue.tempShowInterval,
            .tooltipDelay: DefaultValue.tooltipDelay,
            .showMenuBarTooltips: DefaultValue.showMenuBarTooltips,
            .iconRefreshInterval: DefaultValue.iconRefreshInterval,
        ]
    }
}
