//
//  SearchIndex+Appearance.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

nonisolated extension SearchIndex {
    // MARK: Appearance Settings

    static let appearanceEntries: [SearchEntry] = [
        SearchEntry(
            id: "appearance.roundScreenCorners",
            title: "Round screen corners",
            descriptionText: String(localized: "Draws black over the corners of every display, so they look rounded."),
            pane: .menuBarAppearance,
            section: "Screen corners",
            keywords: ["corners", "rounded", "radius", "screen", "display"],
            property: .appearance("roundScreenCorners")
        ),
        SearchEntry(
            id: "appearance.isDynamic",
            title: "Separate looks for Light and Dark Mode",
            descriptionText: String(localized: "Edit Light and Dark separately. Switch modes below to customize each."),
            pane: .menuBarAppearance,
            keywords: ["dynamic", "light", "dark", "appearance", "mode"],
            property: nil
        ),
        SearchEntry(
            id: "appearance.background",
            title: "Background",
            descriptionText: String(localized: "Fills the menu bar behind or around a custom shape."),
            pane: .menuBarAppearance,
            section: "Background",
            keywords: [
                "background", "style", "solid", "gradient", "stops", "angle", "glass", "clear", "material", "blur", "thickness",
                "light", "dark", "match menu bar icons", "system", "adaptive", "opacity", "shadow", "border",
            ],
            property: nil
        ),
        SearchEntry(
            id: "appearance.barLook",
            title: "Own look",
            descriptionText: String(localized: "Choose a separate appearance for the \(Constants.displayName) Bar. Turn this off to match the menu bar."),
            pane: .thawBar,
            section: "Look",
            keywords: ["bar", "glass", "material", "light", "dark", "match menu bar icons", "system", "color", "gradient", "tint", "fill"],
            property: nil
        ),
        SearchEntry(
            id: "appearance.shape",
            title: "Shape",
            descriptionText: nil,
            pane: .menuBarAppearance,
            section: "Shape",
            keywords: ["shape", "full", "split", "notch", "corners", "round", "bottom", "square", "margin", "inset"],
            property: nil
        ),
        SearchEntry(
            id: "appearance.isInset",
            title: "Inset on notched displays",
            descriptionText: String(localized: "Shrinks the shape slightly so it sits below the notch."),
            pane: .menuBarAppearance,
            section: "Shape",
            keywords: ["inset", "notch", "shape"],
            property: nil
        ),
        SearchEntry(
            id: "appearance.shapeFill",
            title: "Shape fill",
            descriptionText: String(localized: "Colors the area inside the shape."),
            pane: .menuBarAppearance,
            section: "Shape fill",
            keywords: [
                "tint", "fill", "style", "solid", "gradient", "stops", "angle", "glass", "clear", "material", "blur", "thickness",
                "light", "dark", "match menu bar icons", "system", "adaptive", "opacity", "shadow", "border",
            ],
            property: nil
        ),
        SearchEntry(
            id: "appearance.separatesPills",
            title: "Separate pills at spacers",
            descriptionText: String(localized: "Gives each run of icons between spacers its own pill. Add spacers in Layout."),
            pane: .menuBarAppearance,
            section: "Shape",
            keywords: ["pills", "separate", "split", "spacer", "group", "cluster"],
            property: nil
        ),
        SearchEntry(
            id: "appearance.separatesGroups",
            title: "Separate pills for groups",
            descriptionText: String(localized: "Outlines each group of adjacent icons, including icons from the same app."),
            pane: .menuBarAppearance,
            section: "Shape",
            keywords: ["pills", "separate", "split", "group", "cluster"],
            property: nil
        ),
        SearchEntry(
            id: "appearance.classicLook",
            title: "Use Classic Look",
            descriptionText: String(localized: "A frosted, translucent bar across the whole width, like the menu bar before macOS Tahoe."),
            pane: .menuBarAppearance,
            keywords: ["classic", "sequoia", "frosted", "translucent", "blur", "material", "preset"],
            property: nil
        ),
        SearchEntry(
            id: "appearance.colorPalettes",
            title: "Color palettes",
            descriptionText: String(localized: "Save colors you like, then copy them as code or use them in a fill."),
            pane: .menuBarAppearance,
            section: "Color palettes",
            keywords: ["palette", "colors", "swatch", "hex", "css", "nscolor", "uicolor", "swiftui", "copy"],
            property: .appearance("colorPalettes")
        ),
        SearchEntry(
            id: "appearance.reset",
            title: "Reset Appearance",
            descriptionText: String(localized: "Restore the default menu bar appearance."),
            pane: .menuBarAppearance,
            keywords: ["reset", "appearance", "default"],
            property: nil
        ),
    ]
}
