//
//  SearchIndex+Layout.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

nonisolated extension SearchIndex {
    // MARK: Layout Settings

    static let layoutEntries: [SearchEntry] = [
        SearchEntry(
            id: "layout.organize",
            title: "Organize",
            descriptionText: String(localized: "Put the items in each section back in their saved order."),
            pane: .menuBarLayout,
            keywords: ["organize", "arrange", "restore order", "sort", "menu bar", "reorder"],
            property: nil
        ),
        SearchEntry(
            id: "layout.iconRefreshInterval",
            title: "Icon refresh interval",
            descriptionText: String(localized: "How often to refresh changing icons while you view live previews. Requires Screen Recording."),
            pane: .menuBarLayout,
            section: "Overflow and previews",
            keywords: ["refresh", "frequency", "interval", "update", "seconds", "icon", "capture", "image", "screenshot"],
            property: .layout("iconRefreshInterval")
        ),
        SearchEntry(
            id: "layout.newAppArrival",
            title: "When an app adds its first icon",
            descriptionText: String(localized: "Put a new app's first icon where the New Items marker is, or ask which section its icons belong in."),
            pane: .menuBarLayout,
            section: "Sections",
            keywords: ["new", "new items", "new app", "first icon", "ask", "triage", "marker", "arrival"],
            property: .layout("newAppArrival")
        ),
        SearchEntry(
            id: "layout.showAllSectionsOnUserDrag",
            title: "Show every section while dragging",
            descriptionText: String(localized: "While you ⌘-drag an item, hidden sections open so you can drop it into any of them."),
            pane: .menuBarLayout,
            section: "Sections",
            keywords: ["drag", "command", "sections", "drop", "move"],
            property: .layout("showAllSectionsOnUserDrag")
        ),
        SearchEntry(
            id: "layout.revealRoom",
            title: "While Hidden is shown",
            descriptionText: String(localized: "Hide Shown items, or those left of Rebrab’s icon, to make room while your Hidden items are shown."),
            pane: .menuBarLayout,
            section: "Sections",
            keywords: ["room", "reveal", "hidden", "shown", "hide shown items", "left of icon", "make room"],
            property: .layout("revealRoom")
        ),
        SearchEntry(
            id: "advanced.enableAlwaysHiddenSection",
            title: "Always Hidden",
            descriptionText: String(localized: "Adds a third section for items you rarely need. They stay out of sight when you show your Hidden items."),
            pane: .menuBarLayout,
            section: "Sections",
            keywords: ["always hidden", "always-hidden", "section", "enable", "enable the always-hidden section"],
            property: .layout("enableAlwaysHiddenSection")
        ),
        SearchEntry(
            id: "advanced.sectionDividerStyle",
            title: "Section divider style",
            descriptionText: nil,
            pane: .menuBarLayout,
            section: "Sections",
            keywords: ["divider", "style", "chevron", "line", "dot", "slash", "custom", "image", "separator", "section"],
            property: .layout("sectionDividerStyle")
        ),
        SearchEntry(
            id: "layout.spacers",
            title: "Spacers",
            descriptionText: String(localized: "Insert empty gap items into the menu bar and adjust their width."),
            pane: .menuBarLayout,
            section: "Spacers",
            keywords: ["spacer", "gap", "space", "separator", "width"],
            property: nil
        ),
        SearchEntry(
            id: "layout.requireOptionForSpacerEdit",
            title: "Require Option-click to edit menu bar spacers",
            descriptionText: String(localized: "Right-click a spacer to edit or remove it."),
            pane: .menuBarLayout,
            section: "Spacers",
            keywords: ["spacer", "gap", "option", "alt", "option-click", "right-click"],
            property: .layout("requireOptionForSpacerEdit")
        ),
        SearchEntry(
            id: "layout.resetMenuBarLayout",
            title: "Reset menu bar layout",
            descriptionText: String(localized: "Moves every movable item except the \(Constants.displayName) icon to the selected section, just like a fresh install."),
            pane: .menuBarLayout,
            keywords: ["reset", "layout", "fresh", "visible", "hidden", "arrange"],
            property: nil
        ),
    ]
}
