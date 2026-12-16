//
//  SearchIndex+Panes.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

nonisolated extension SearchIndex {
    // MARK: Pane Rows

    static let paneEntries: [SearchEntry] = [
        SearchEntry(
            id: "pane.general",
            title: "General",
            descriptionText: nil,
            pane: .general,
            keywords: ["general", "launch", "startup", "login", "icon", "reveal", "show", "hide", "hover", "click", "scroll", "rehide", "gesture"],
            property: nil
        ),
        SearchEntry(
            id: "pane.privacy",
            title: "Privacy",
            descriptionText: nil,
            pane: .privacy,
            keywords: ["privacy", "permissions", "accessibility", "screen recording", "network", "what thaw sees", "data", "tracking", "analytics"],
            property: nil
        ),
        SearchEntry(
            id: "pane.menuBarLayout",
            title: "Layout",
            descriptionText: nil,
            pane: .menuBarLayout,
            keywords: ["layout", "arrange", "drag", "reorder", "sections", "reset", "overflow", "system items", "always hidden", "divider"],
            property: nil
        ),
        SearchEntry(
            id: "pane.widgets",
            title: "Widgets",
            descriptionText: nil,
            pane: .widgets,
            keywords: ["widgets", "widget", "glance", "custom icon", "combined icon", "battery", "wi-fi", "panel", "status menu"],
            property: nil
        ),
        SearchEntry(
            id: "pane.displays",
            title: "Displays",
            descriptionText: nil,
            pane: .displays,
            keywords: ["display", "monitor", "screen", "notch", "spacing", "ice bar", "thaw bar", "arrangement"],
            property: nil
        ),
        SearchEntry(
            id: "pane.notch",
            title: "Notch",
            descriptionText: String(localized: "Live activities beside the notch and a tray that opens from it, with modules you turn on one by one."),
            pane: .notch,
            keywords: ["notch", "island", "top shelf", "tray", "live activity", "now playing", "shelf", "clipboard", "weather", "calendar", "agents"],
            property: nil
        ),
        SearchEntry(
            id: "pane.thawBar",
            titleKey: "\(Constants.displayName) Bar",
            titleText: "\(Constants.displayName) Bar",
            descriptionText: String(localized: "Turn the \(Constants.displayName) Bar on per display, choose its layout, and set where it opens."),
            pane: .thawBar,
            sectionKey: nil,
            sectionText: nil,
            keywords: ["ice bar", "thaw bar", "hidden", "separate bar", "layout", "horizontal", "vertical", "grid", "placement", "location", "dedicated bar"],
            property: nil
        ),
        SearchEntry(
            id: "pane.spaces",
            title: "Spaces",
            descriptionText: nil,
            pane: .displays,
            keywords: ["spaces", "space", "desktop", "desktops", "fullscreen", "mission control", "hide", "reveal", "strip"],
            property: nil
        ),
        SearchEntry(
            id: "pane.menuBarAppearance",
            title: "Appearance",
            descriptionText: nil,
            pane: .menuBarAppearance,
            keywords: ["appearance", "tint", "color", "shadow", "border", "shape", "background", "dark mode", "fill", "glass"],
            property: nil
        ),
        SearchEntry(
            id: "pane.hotkeys",
            title: "Shortcuts",
            descriptionText: nil,
            pane: .hotkeys,
            keywords: ["hotkey", "shortcut", "keyboard", "toggle", "search"],
            property: nil
        ),
        SearchEntry(
            id: "pane.profiles",
            title: "Profiles",
            descriptionText: nil,
            pane: .profiles,
            keywords: ["profile", "preset", "layout", "snapshot"],
            property: nil
        ),
        SearchEntry(
            id: "profiles.startup",
            title: "Startup profile",
            descriptionText: String(localized: "Use this profile when no Focus, Space or display selects one."),
            pane: .profiles,
            section: "Profiles",
            keywords: ["profile", "startup", "launch", "default", "login", "automatic"],
            property: nil
        ),
        SearchEntry(
            id: "profiles.shortcuts",
            title: "Profile shortcuts",
            descriptionText: String(localized: "Apply a profile with a keyboard shortcut."),
            pane: .profiles,
            section: "What switches to this profile",
            keywords: ["profile", "shortcut", "hotkey", "keyboard", "apply", "switch"],
            property: nil
        ),
        SearchEntry(
            id: "profiles.switching",
            title: "Switch profiles by display, Space or Focus",
            descriptionText: String(localized: "Choose a display, an exact combination of monitors, a Space or a Focus to switch profiles."),
            pane: .profiles,
            section: "What switches to this profile",
            keywords: ["switch", "automatic", "display", "displays", "monitor", "combination", "dock", "space", "focus", "focus filter", "profile switching"],
            property: nil
        ),
        SearchEntry(
            id: "profiles.confirmation",
            title: "Show when a profile is applied",
            descriptionText: String(localized: "Name the profile on screen after a switch from a shortcut, a trigger, the menu bar or an automatic switch."),
            pane: .profiles,
            section: "Confirmation",
            keywords: ["profile", "confirmation", "applied", "hud", "notify", "switch", "announce"],
            property: nil
        ),
        SearchEntry(
            id: "profiles.sync",
            title: "Sync between Macs",
            descriptionText: String(localized: "Share saved profiles and visibility settings through a folder you choose."),
            pane: .profiles,
            section: "Sync between Macs",
            keywords: ["sync", "iCloud", "folder", "share", "presets", "settings", "conflicts"],
            property: nil
        ),
        SearchEntry(
            id: "pane.scripts",
            title: "Scripts",
            descriptionText: String(localized: "Run scripts before and after a profile switches."),
            pane: .scripts,
            keywords: ["scripts", "scripting", "shell", "applescript", "hook", "automation", "profile switch"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.otherApps",
            title: "Apps that change settings",
            descriptionText: String(localized: "Apps you approve can change settings with rebrab:// links."),
            pane: .privacy,
            keywords: ["url", "scheme", "rebrab://", "other apps", "allow", "approve", "xpc"],
            property: nil
        ),
        SearchEntry(
            id: "privacy.menuBarAccess",
            title: "End Menu Bar Access Now",
            descriptionText: String(localized: "Ends the grants you gave to apps and Shortcuts to read or press menu bar items."),
            pane: .privacy,
            keywords: ["menu bar access", "revoke", "grant", "shortcuts", "read items", "press items", "end", "deputy"],
            property: nil
        ),
        SearchEntry(
            id: "pane.triggers",
            title: "Triggers",
            descriptionText: String(localized: "Show menu bar items while an app is running."),
            pane: .triggers,
            keywords: ["trigger", "app running", "launch", "quit", "conditional", "show", "reveal", "rules", "automation"],
            property: nil
        ),
        SearchEntry(
            id: "pane.tools",
            title: "Troubleshooting",
            descriptionText: nil,
            pane: .tools,
            keywords: ["tools", "diagnostics", "logging", "logs", "reset", "cache", "permissions", "control center", "troubleshoot"],
            property: nil
        ),
        SearchEntry(
            id: "pane.modules",
            title: "Modules",
            descriptionText: "Optional parts of Rebrab that run as their own apps.",
            pane: .modules,
            keywords: ["extras", "module", "modules", "extension", "add-on", "plugin", "automation", "scripts", "optional"],
            property: nil
        ),
        SearchEntry(
            id: "modules.profiles",
            title: "Profiles",
            descriptionText: String(localized: "Turn saved layouts that switch by display, Space, Focus or shortcut on or off."),
            pane: .modules,
            keywords: ["profiles", "module", "layouts", "switch", "on", "off"],
            property: nil
        ),
        SearchEntry(
            id: "modules.scripts",
            title: "Scripts",
            descriptionText: String(localized: "Turn the Scripts module on or off."),
            pane: .modules,
            keywords: ["scripts", "module", "automation", "on", "off"],
            property: nil
        ),
        SearchEntry(
            id: "modules.triggers",
            title: "Triggers",
            descriptionText: String(localized: "Turn the Triggers module on or off."),
            pane: .modules,
            keywords: ["triggers", "module", "app running", "icon changes", "on", "off"],
            property: nil
        ),
        SearchEntry(
            id: "modules.widgets",
            title: "Widgets",
            descriptionText: String(localized: "Turn the Widgets module on or off."),
            pane: .modules,
            keywords: ["widgets", "module", "battery", "wi-fi", "status icon", "on", "off"],
            property: nil
        ),
        SearchEntry(
            id: "scripts.profileSwitch",
            title: "Before and after a profile switches",
            descriptionText: String(localized: "Opens the Scripts module, where you edit the scripts that run when a profile switches."),
            pane: .scripts,
            keywords: ["scripts", "before", "after", "profile switch", "hook", "shell", "applescript", "edit"],
            property: nil
        ),
        SearchEntry(
            id: "pane.about",
            title: "About",
            descriptionText: nil,
            pane: .about,
            keywords: ["about", "version", "update", "credits", "license"],
            property: nil
        ),
    ]
}
