//
//  MenuBarPresentationProvider.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

/// Where callers get the system menu bar's presentation and item spotlight. The controller is made once, on the main actor.
/// Consumers use MenuBarPresentationControlling.isSupported, not the OS version, to gate reveal and the global hide.
@MainActor
enum MenuBarPresentationProvider {
    private static let controller = PresentationController()

    static let current: any MenuBarPresentationControlling = controller

    /// Spotlighting a real item from Rebrab's UI; nil until the app has given it an item list.
    static var itemSpotlighting: (any MenuBarItemSpotlighting)? {
        controller.canSpotlight ? controller : nil
    }

    /// Tells the spotlight where the items drawn now are, by identity, or nil when the bar can't be read. The app sets it once it has an item list.
    static func setDrawnItems(_ items: @escaping @MainActor () async -> [(identifier: String, frame: CGRect)]?) {
        controller.drawnItems = items
    }

    /// Tells the hide check whether a menu bar menu is open, since the pointer in a menu is not a bar that failed to hide.
    static func setMenuOpen(_ isOpen: @escaping @MainActor () async -> Bool) {
        controller.isMenuOpen = isOpen
    }

    /// Hiding changed (a section hid or showed items): a lit outline is judged again at once, not at the next tick.
    static func spotlightInputsChanged() {
        Task { @MainActor in await controller.refreshSpotlight() }
    }

    /// Whether the system menu bar can be told apart per Space: it can't, and the Spaces page says so.
    static var supportsPerSpaceControl: Bool {
        PresentationController.supportsPerSpace
    }

    /// The system's auto-hide setting as it stands, for the pages that mirror it. Nil when it was never written.
    static func storedAutohideHidesOnDesktop() -> Bool? {
        SystemMenuBarAutohideStore.storedHidesOnDesktop()
    }
}
