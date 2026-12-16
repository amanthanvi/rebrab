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
        if unit.machine.isOpen, let page {
            // Never redirect a drop, a child sheet or an interaction in another panel.
            guard !unit.machine.isDragging, !unit.hasVisibleChildWindow, !isOpeningBlocked(),
                  unit.offeredPages.contains(where: { $0.id == page }) else { return }
            if page != unit.model.selectedPage || !unit.wantsKeyboard {
                unit.handle(open)
                guard unit.machine.isOpen, units[unit.screen.displayID] === unit else { return }
                unit.model.pages = unit.offeredPages
                unit.wantsKeyboard = true
                unit.model.selectedPage = page
                unit.bindPage(requested: page)
                unit.panel?.takeKeyboard(onPress: true)
                if unit.isPointerInside { unit.handle(.pointerEntered) }
                return
            }
        }
        // Opening on a page: the open that this starts draws it first (requestedPage).
        unit.requestedPage = unit.machine.isOpen ? nil : page
        unit.handle(unit.machine.isOpen ? .forceClose : open)
        if !unit.machine.isOpen { unit.requestedPage = nil }
    }

    var pointerUnit: IslandUnit? {
        let point = pointerLocation()
        return units.values.first { $0.screen.screen.frame.contains(point) }
            ?? units.values.min { $0.screen.displayID < $1.screen.displayID }
    }

    /// A module can retire while its tray is open, including when a profile changes.
    /// Drop its view closure and keyboard request before it shuts down.
    public func refreshPages() {
        for unit in units.values {
            let pages = unit.machine.isOpen ? unit.offeredPages : []
            guard pages.map(\.id) != unit.model.pages.map(\.id) else { continue }
            unit.model.pages = pages
            if !pages.contains(where: { $0.id == unit.model.selectedPage }) {
                unit.model.selectedPage = pages.first?.id
            }
        }
    }

    /// Keyboard interaction with this tray counts just as pointer entry does.
    /// A shortcut timeout must never dismiss a search as the user types.
    func noteKeyboardInput(in window: NSWindow?) {
        guard let panel = window as? IslandPanel,
              let unit = units.values.first(where: { $0.panel === panel }),
              unit.isDeliberatelyOpen, unit.machine.deadline != nil,
              !unit.machine.isDragging, !isOpeningBlocked() else { return }
        unit.handle(.requestOpen)
    }

    /// The page an open tray shows on a display, or nil while it isn't open there.
    public func openPage(on displayID: CGDirectDisplayID) -> ModuleID? {
        guard let unit = units[displayID], unit.machine.isOpen else { return nil }
        return unit.model.selectedPage
    }
}
