//
//  MenuBarDisplayLooks.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Display IDs are session-local. Only the Space keys belong in the saved look.
nonisolated struct MenuBarDisplayLooks: Equatable {
    var spaces: [CGDirectDisplayID: CGSSpaceID]
    var keys: [CGSSpaceID: String]

    func look(
        on display: CGDirectDisplayID,
        base: MenuBarAppearanceConfigurationV2,
        overrides: [String: MenuBarAppearanceConfigurationV2]
    ) -> MenuBarAppearanceConfigurationV2 {
        guard let space = spaces[display] else { return base }
        return MenuBarAppearanceManager.effectiveConfiguration(
            base: base, overrides: overrides, activeSpaceID: space, activeSpaceKey: keys[space]
        )
    }

    /// Preview a shared edit on every display that shares the look. A Space's own edit stays local.
    func previews(
        on display: CGDirectDisplayID,
        active: CGSSpaceID,
        overrides: [String: MenuBarAppearanceConfigurationV2]
    ) -> Bool {
        func hasOverride(_ id: CGSSpaceID) -> Bool {
            keys[id].flatMap { overrides[$0] } != nil || overrides[String(id)] != nil
        }
        if hasOverride(active) { return spaces[display] == active }
        return spaces[display].map { !hasOverride($0) } ?? true
    }
}

extension MenuBarAppearanceConfigurationV2 {
    /// A shape's dormant tint, border and shadow should neither render nor start work.
    @MainActor
    func menuBarFill(preview: MenuBarAppearancePartialConfiguration? = nil) -> MenuBarAppearancePartialConfiguration {
        var fill = preview ?? current
        if shapeKind == .noShape {
            fill.tintKind = .noTint
            fill.hasBorder = false
            fill.hasShadow = false
        }
        return fill
    }
}

nonisolated extension MenuBarAppearancePartialConfiguration {
    var needsOverlay: Bool {
        tintKind != .noTint || hasBorder || hasShadow || backgroundKind != .none || backgroundHasBorder || backgroundHasShadow
    }

    var readsIconShade: Bool {
        (tintKind == .glass && tintGlassStyle.followsIconShade && effectiveTintMode == .menuBarIcons)
            || (backgroundKind == .glass && backgroundGlassStyle.followsIconShade && effectiveBackgroundMode == .menuBarIcons)
    }
}

/// Retain at most one overlay per display with a visible effect. A color or Space change
/// reuses the same window even when another display was disconnected or resized.
@MainActor
final class MenuBarOverlaySet {
    private struct Geometry: Equatable {
        let frame: CGRect
        let scale: CGFloat
        let hasNotch: Bool

        init(_ screen: NSScreen) {
            frame = screen.frame
            scale = screen.backingScaleFactor
            hasNotch = screen.hasNotch
        }
    }

    private var geometry = [CGDirectDisplayID: Geometry]()
    private(set) var panels = Set<MenuBarOverlayPanel>()

    func reconcile(_ desired: Set<CGDirectDisplayID>, appState: AppState) {
        let screens = NSScreen.managedScreens.filter { desired.contains($0.displayID) }
        var needed = Dictionary(screens.map { ($0.displayID, $0) }) { first, _ in first }
        for panel in panels {
            let id = panel.owningScreen.displayID
            if let screen = needed[id], geometry[id] == Geometry(screen) {
                needed[id] = nil
            } else {
                panels.remove(panel)
                geometry[id] = nil
                panel.close()
            }
        }
        for (id, screen) in needed {
            let panel = MenuBarOverlayPanel(appState: appState, owningScreen: screen)
            panels.insert(panel)
            geometry[id] = Geometry(screen)
            panel.needsShow = true
        }
    }
}
