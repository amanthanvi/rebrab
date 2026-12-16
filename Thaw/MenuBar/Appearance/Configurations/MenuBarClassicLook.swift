//
//  MenuBarClassicLook.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// The classic menu bar: the frosted, translucent bar macOS drew before Tahoe made it clear.
/// A whole-width blur of the wallpaper, in no shape, with no tint, border or shadow. The blur
/// follows Light and Dark Mode by itself, so one look serves both.
nonisolated extension MenuBarAppearancePartialConfiguration {
    static let classicLook: MenuBarAppearancePartialConfiguration = {
        var look = MenuBarAppearancePartialConfiguration.defaultConfiguration
        look.backgroundKind = .material
        look.backgroundMaterialThickness = .ultraThick
        look.backgroundHasShadow = false
        look.backgroundHasBorder = false
        look.tintKind = .noTint
        look.hasShadow = false
        look.hasBorder = false
        return look
    }()
}

nonisolated extension MenuBarAppearanceConfigurationV2 {
    /// This configuration with the classic look in every mode and no shape. Everything else a
    /// configuration holds, such as the Thaw Bar's own look, is left as it was.
    func applyingClassicLook() -> MenuBarAppearanceConfigurationV2 {
        var copy = self
        copy.shapeKind = .noShape
        copy.separatesPills = false
        copy.separatesGroups = false
        copy.staticConfiguration = .classicLook
        copy.lightModeConfiguration = .classicLook
        copy.darkModeConfiguration = .classicLook
        return copy
    }

    /// Whether the menu bar already wears the classic look, so offering it again would change nothing.
    var isClassicLook: Bool {
        shapeKind == .noShape
            && staticConfiguration == .classicLook
            && lightModeConfiguration == .classicLook
            && darkModeConfiguration == .classicLook
    }
}
