//
//  MenuBarItemImageCache+Stable.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

extension MenuBarItemImageCache {
    /// The item's in-memory picture, only when its look is classified stable (NS-SURF-019's page: an old picture of a
    /// clock or a battery would mislead). Like `image(for:)`, it captures nothing and writes nothing to disk; a hit moves
    /// the item up the cache's in-memory access order, as every `image(for:)` read does.
    func image(for tag: MenuBarItemTag, onlyIfStable: Bool) -> MenuBarItemGlyphCapture? {
        guard onlyIfStable else { return image(for: tag) }
        return UnderTheNotchRules.picture(granted: true, cached: image(for: tag), volatility: volatilityIndex.volatility(of: tag))
    }
}
