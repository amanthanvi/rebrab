//
//  IslandController+Tray.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// The tray shortcut, and a module's own shortcut that opens the tray on its page (NS-SHELF-010).
extension IslandController {
    /// Opens the tray on the pointer's screen, or closes it if it is open there. With
    /// `holdFor`, a tray the pointer never comes into closes after that many seconds
    /// (NS-SURF-027); without it, it stays open until closed. With `page`, a module's own shortcut
    /// opens it on that module's page instead of the default one (NS-SHELF-010).
    public func toggleTray(holdFor seconds: TimeInterval? = nil, page: ModuleID? = nil) {
        guard let unit = pointerUnit else { return }
        let open: TrayMachine.Event = seconds.map { TrayMachine.Event.requestOpenBriefly(seconds: $0) } ?? .requestOpen
        // Opening on a page: the open that this starts draws it first (requestedPage).
        unit.requestedPage = unit.machine.isOpen ? nil : page
        unit.handle(unit.machine.isOpen ? .forceClose : open)
        if !unit.machine.isOpen { unit.requestedPage = nil }
    }

    var pointerUnit: IslandUnit? {
        units.values.first { $0.screen.screen.frame.contains(NSEvent.mouseLocation) } ?? units.values.first
    }

    /// The page an open tray shows on a display, or nil while it isn't open there.
    public func openPage(on displayID: CGDirectDisplayID) -> ModuleID? {
        guard let unit = units[displayID], unit.machine.isOpen else { return nil }
        return unit.model.selectedPage
    }
}
