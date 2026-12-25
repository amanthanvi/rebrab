//
//  HIDEventManager+HoverThawIcon.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit

extension HIDEventManager {
    /// Hover and click state for Thaw's icon. Static so ControlItem can read it;
    /// the app has one HIDEventManager.
    static var thawIconHoverGate = ThawIconHoverGate()

    /// Whether hover may reveal the hidden section here: Thaw's shown icon while no press has latched it, or, when the
    /// user chose that area, empty menu bar space.
    func isMouseOnHoverRevealSpot(appState: AppState, screen: NSScreen) -> Bool {
        guard isMouseInsideMenuBar(screen: screen), !isMouseInsideNotch(screen: screen) else {
            return false
        }
        // The icon first: it takes one frame, while empty space has to rule out every item and the front app's menus.
        if isMouseOnShownThawIcon(appState: appState) {
            return Self.thawIconHoverGate.mayArmFromIcon && isMouseOverDrawnBar(appState: appState, screen: screen)
        }
        return configuration.hoverArea.includesEmptySpace(showsIcon: configuration.showThawIcon)
            && isMouseInsideEmptyMenuBarSpace(appState: appState, screen: screen)
    }

    /// Whether the pointer is over Thaw's icon, not the collapsed stand-in left
    /// while the icon is turned off.
    private func isMouseOnShownThawIcon(appState: AppState) -> Bool {
        guard let iconWindow = appState.menuBarManager.section(withName: .visible)?.controlItem.window else {
            return false
        }
        return ThawIconHoverGate.isHoverTarget(
            showsIcon: configuration.showThawIcon,
            iconWidth: iconWindow.frame.width
        ) && isMouseInsideThawIcon(appState: appState)
    }

    /// Lets the icon arm a hover reveal again once the pointer has left it.
    func releaseThawIconHoverLatchIfPointerLeft(appState: AppState) {
        guard Self.thawIconHoverGate.isLatched else {
            return
        }
        Self.thawIconHoverGate.notePointer(onIcon: isMouseOnShownThawIcon(appState: appState))
    }

    /// Records a press for the icon's hover. A press soon after a hover reveal
    /// hands the reveal to the click, which keeps it open for the full rehide interval.
    func noteThawIconPress(appState: AppState) {
        let adopts = Self.thawIconHoverGate.notePress(
            onIcon: isMouseOnShownThawIcon(appState: appState),
            isHoverReveal: isHoverReveal,
            at: .now
        )
        guard adopts else {
            return
        }
        Self.diagLog.debug("hover: a click on the Rebrab icon keeps the section hover just revealed")
        isHoverReveal = false
    }
}

extension ControlItem {
    /// Whether this click on Thaw's icon leaves section open because hover just revealed it.
    func keepsHoverRevealOpen(_ section: MenuBarSection) -> Bool {
        guard identifier == .visible else {
            return false
        }
        return HIDEventManager.thawIconHoverGate.claimClick(at: .now) && !section.isHidden
    }
}
