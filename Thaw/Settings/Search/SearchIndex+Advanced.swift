//
//  SearchIndex+Advanced.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

nonisolated extension SearchIndex {
    // MARK: Advanced Settings

    static let advancedEntries: [SearchEntry] = [
        SearchEntry(
            id: "lab.enableMenuBarItemDescenders",
            title: "Show item details on hover",
            descriptionText: String(localized: "Hangs a small readout below a menu bar item while the pointer rests on it."),
            pane: .visibility,
            section: "On hover",
            keywords: ["hover", "details", "readout", "descender", "notch", "tooltip", "weather"],
            property: .visibility("enableMenuBarItemDescenders")
        ),
        SearchEntry(
            id: "lab.zenModeWhileRecording",
            title: "Zen Mode while the camera or microphone is on",
            descriptionText: String(localized: "Turns on Zen Mode while any app uses the camera or microphone, then turns it off when they go idle."),
            pane: .visibility,
            section: "Zen Mode",
            keywords: ["presenter", "presentation", "recording", "screen", "capture", "zen", "collapse", "hide", "camera", "microphone", "call", "meeting", "clean"],
            property: .visibility("zenModeWhileRecording")
        ),
        SearchEntry(
            id: "layout.standardAppleItems",
            title: "Manage Apple items in Standard",
            descriptionText: String(localized: "Temporarily change the Menu Bar switches for Time Machine, Siri and Weather."),
            pane: .menuBarLayout,
            section: "Apple’s items",
            keywords: ["standard", "siri", "time machine", "backup", "weather"],
            property: .layout("enableStandardAppleItems")
        ),
        SearchEntry(
            id: "layout.perAppAppleItems",
            title: "Manage Apple items in Per-app",
            descriptionText: String(localized: "Use the Menu Bar switches for Siri, Spotlight, Time Machine, Weather, VPN and the Input menu."),
            pane: .menuBarLayout,
            section: "Apple’s items",
            keywords: ["per-app", "siri", "spotlight", "time machine", "backup", "weather", "vpn", "input menu", "text input", "keyboard"],
            property: .layout("enablePerAppAppleItems")
        ),
        SearchEntry(
            id: "layout.replaceControlCenterItems",
            title: "Replace Control Center items",
            descriptionText: String(localized: "Puts \(Constants.displayName) icons in place of Focus, AirDrop, Now Playing and Fast User Switching, so you can move or hide them."),
            pane: .menuBarLayout,
            section: "Apple’s items",
            keywords: [
                "focus", "do not disturb", "dnd", "moon", "airdrop", "now playing", "music", "user", "fast user switching",
                "menu extra", "system item", "replace", "replacement", "stand-in",
            ],
            property: .layout("enableModuleStandIns")
        ),
        SearchEntry(
            id: "layout.liveActivities",
            title: "Live Activities",
            descriptionText: String(localized: "macOS manages Live Activities. See what Apple lets you turn off."),
            pane: .menuBarLayout,
            section: "Apple’s items",
            keywords: ["live activity", "live activities", "iphone", "pill", "island", "apple", "turn off", "hide"],
            property: nil
        ),
        SearchEntry(
            id: "lab.enableDesktopMenuHiding",
            title: "Hide app menus on the desktop",
            descriptionText: String(localized: "Covers the Finder's menu titles while the desktop is frontmost. The Apple menu stays."),
            pane: .general,
            section: "Menu bar behavior",
            keywords: ["finder", "desktop", "menus", "menu titles", "hide", "app menus", "cover", "clean"],
            property: .general("enableDesktopMenuHiding")
        ),
        SearchEntry(
            id: "lab.enableControlItemPanel",
            title: "Panel instead of the status menu",
            descriptionText: String(localized: "Right-click \(Constants.displayName)’s icon to get a panel of controls instead of a menu of text."),
            pane: .widgets,
            section: "\(Constants.displayName)'s menu and icon",
            keywords: ["panel", "status menu", "menu", "right-click", "icon", "controls", "sections", "zen", "profile", "swap"],
            property: .widgets("enableControlItemPanel")
        ),
        SearchEntry(
            id: "general.menuBarSearchPresentation",
            title: "Search panel layout",
            descriptionText: String(localized: "Choose whether the search panel lists your items before you type."),
            pane: .visibility,
            section: "Menu bar search",
            keywords: [
                "search", "panel", "layout", "style", "launcher", "spotlight", "floe",
                "compact", "extended", "list", "collapse",
            ],
            property: .visibility("menuBarSearchPresentation")
        ),
        SearchEntry(
            id: "general.menuBarSearchPlacement",
            title: "Where search opens",
            descriptionText: String(localized: "Open the search panel centered, at the pointer, or where you last dragged it."),
            pane: .visibility,
            section: "Menu bar search",
            keywords: [
                "search", "panel", "position", "place", "placement", "open", "opens", "location", "where",
                "pointer", "mouse", "cursor", "centered", "center", "saved", "drag", "move", "remember",
            ],
            property: .visibility("menuBarSearchPlacement")
        ),
        SearchEntry(
            id: "general.showSearchShortcutBar",
            title: "Show shortcut bar",
            descriptionText: String(localized: "The bar under the results with Settings, Rename, Actions and their keyboard shortcuts. The shortcuts work either way."),
            pane: .visibility,
            section: "Menu bar search",
            keywords: ["search", "panel", "shortcut", "bar", "bottom", "footer", "hints", "keys", "rename", "actions", "hide", "minimal"],
            property: nil
        ),
        SearchEntry(
            id: "general.rememberSearchQuery",
            title: "Remember last search",
            descriptionText: String(localized: "Open search with the text you last typed."),
            pane: .visibility,
            section: "Menu bar search",
            keywords: ["search", "query", "remember", "last", "keep", "text", "restore"],
            property: nil
        ),
        SearchEntry(
            id: "general.showMenuBarTooltips",
            title: "Show item names on hover",
            descriptionText: String(localized: "Show a tooltip when hovering over menu bar items in the actual menu bar."),
            pane: .visibility,
            section: "On hover",
            keywords: ["tooltip", "hover", "menu bar"],
            property: .visibility("showMenuBarTooltips")
        ),
        SearchEntry(
            id: "visibility.zenClearsPerApp",
            title: "Use Standard hiding during Zen Mode",
            descriptionText: String(localized: "Temporarily hide shown items without changing their Per-app switches."),
            pane: .visibility,
            section: "Zen Mode",
            keywords: ["presenting", "per-app", "hide", "clear"],
            property: .visibility("zenClearsPerApp")
        ),
        SearchEntry(
            id: "visibility.zenHidesControlIcon",
            title: "Hide Rebrab’s icon in Zen Mode",
            descriptionText: String(localized: "Hide the menu bar icon while the Toggle Zen Mode shortcut is available."),
            pane: .visibility,
            section: "Zen Mode",
            keywords: ["presenting", "focus", "icon", "shortcut"],
            property: .visibility("zenHidesControlIcon")
        ),
        SearchEntry(
            id: "visibility.zenKeepsControls",
            title: "Keep the clock and Control Center in Zen Mode",
            descriptionText: String(localized: "Leave the clock and Control Center in their usual sections when Standard hiding clears the bar."),
            pane: .visibility,
            section: "Zen Mode",
            keywords: ["clock", "control center", "zen", "presenting", "time", "date"],
            property: .visibility("zenKeepsControls")
        ),
        SearchEntry(
            id: "advanced.autoZenWhileSharingScreen",
            title: "Zen Mode while sharing your screen",
            descriptionText: String(localized: "Turns on Zen Mode while you share your screen or mirror a display."),
            pane: .visibility,
            section: "Zen Mode",
            keywords: ["zen", "presenting", "present", "share", "sharing", "mirror", "screen", "projector", "meeting"],
            property: .visibility("autoZenWhileSharingScreen")
        ),
        SearchEntry(
            id: "automation.menuBarItemAlertReveals",
            title: "Show an item when its icon changes",
            descriptionText: String(localized: "Briefly shows a hidden item in the menu bar when its icon changes, so you see its alert."),
            pane: .triggers,
            section: "When an icon changes",
            keywords: ["reveal", "alert", "icon", "change", "badge", "notification", "hidden", "temporarily"],
            property: nil
        ),
        SearchEntry(
            id: "advanced.hideApplicationMenus",
            title: "Hide app menus when showing items",
            descriptionText: String(localized: "Make more room in the menu bar by hiding the current app menus if needed."),
            pane: .general,
            section: "Menu bar behavior",
            keywords: ["app menus", "hide", "application", "menu bar"],
            property: .general("hideApplicationMenus")
        ),
        SearchEntry(
            id: "advanced.enableSecondaryContextMenu",
            titleKey: "Option-right-click the menu bar for the \(Constants.displayName) menu",
            titleText: "Option-right-click the menu bar for the \(Constants.displayName) menu",
            descriptionText: String(localized: "Option-right-click an empty area of the menu bar to open a minimal version of \(Constants.displayName)'s menu. A plain right-click there opens macOS's own menu."),
            pane: .general,
            sectionKey: "Menu bar behavior",
            sectionText: "Menu bar behavior",
            keywords: ["context menu", "right click", "right-click", "option-right-click", "secondary", "secondary context menu"],
            property: .general("enableSecondaryContextMenu")
        ),
        SearchEntry(
            id: "advanced.enableNativeAppHiding",
            title: "Hiding method",
            descriptionText: String(localized: "Per-app uses System Settings and keeps Live Activities on the menu bar. Standard can hide Clock and Control Center."),
            pane: .menuBarLayout,
            section: "Hiding",
            keywords: [
                "live activities", "camera", "microphone", "indicator", "native", "standard", "everything", "hiding", "method",
                "notification center", "clock", "control center", "siri",
            ],
            property: .layout("enableNativeAppHiding")
        ),
        SearchEntry(
            id: "general.appLanguage",
            title: "App language",
            descriptionText: String(localized: "Use the app in a different language than the system."),
            pane: .general,
            section: "Language and theme",
            keywords: ["language", "locale", "translation", "localization", "override"],
            property: nil
        ),
    ]
}
