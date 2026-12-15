//
//  MenuBarSection+Zen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// The reveal gesture's stand-down during Zen Mode (MB-REV-016), kept out of MenuBarSection.swift, which is at its size.
extension MenuBarSection {
    private static let zenLog = DiagLog(category: "MenuBarSection")

    /// Whether a reveal from origin stands down because Zen Mode is on: only a gesture does. A click, a hotkey, the icon
    /// and Rebrab's own reveals decide for themselves.
    static func gestureStandsDown(_ origin: RevealOrigin, isZenModeActive: Bool) -> Bool {
        origin == .gesture && isZenModeActive
    }

    /// show()'s first line: a gesture during Zen reveals nothing, and leaves no trace of ownership or hover behind.
    func standsDownForZen(_ origin: RevealOrigin) -> Bool {
        guard Self.gestureStandsDown(origin, isZenModeActive: menuBarManager?.isZenModeActive == true) else { return false }
        Self.zenLog.debug("show: a gesture during Zen reveals nothing")
        return true
    }
}
