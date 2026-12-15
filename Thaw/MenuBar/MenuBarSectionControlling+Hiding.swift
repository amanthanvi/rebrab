//
//  MenuBarSectionControlling+Hiding.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

extension MenuBarSectionControlling {
    /// Whether to warn that hiding isn't supported. Until Rebrab's own section
    /// controller lands, the inert stub is the only controller and hiding is
    /// never available, so the warning shows whenever the controller says so.
    var isHidingUnavailable: Bool {
        !isHidingAvailable
    }
}
