//
//  SearchIndex+Notch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// The registry's module IDs and network declarations are main-actor metadata.
/// Reading them doesn't make a module, including in the separate Settings process.
@MainActor
extension SearchIndex {
    static let notchEntries = notchEntries(in: .current)

    static func notchEntries(in registry: NotchModuleRegistry) -> [SearchEntry] {
        guard registry.isAvailable else { return [] }
        let ids = registry.modules.map(\.id)
        var rows: [SearchEntry] = [
            .notch("enabled", "Use the notch", nil, ["enable", "island", "live activities", "tray"]),
            .notch("tour", "Notch tour", nil, ["show the notch tour", "replay", "walkthrough"]),
            .notch("displayChoice", "Show on", "Displays and ears", ["display", "monitor", "screen", "active display"]),
            .notch("showsWithoutNotch", "Show the Floating Capsule on displays without a notch", "Displays and ears", ["pill", "external display"]),
            .notch("earWidth", "Ear width", "Displays and ears", ["space", "size", "live activities", "reserve room"]),
            .notch("appearance", "Background", "Displays and ears", ["appearance", "glass", "black", "blur", "tray background"]),
            .notch("opensOnHover", "Open when the pointer rests on the notch", "Opening and closing", ["open on hover", "tray"]),
            .notch("hoverDelay", "Wait before opening", "Opening and closing", ["hover delay", "opening delay", "seconds"]),
            .notch("opensOnClick", "Open with a click on the notch", "Opening and closing", ["open on click", "tray"]),
            .notch("previewsOnHover", "Preview a live activity when the pointer rests on it", "Opening and closing", ["hover preview", "live activities"]),
            .notch("autoHideDelay", "Close after the pointer leaves", "Opening and closing", ["auto hide", "close delay", "timeout"]),
            .notch("hotkeyHold", "Opened from a shortcut, close after", "Opening and closing", ["tray shortcut timeout", "hotkey", "seconds", "until closed"]),
        ]
        if ids.contains("shelf") {
            rows.append(.notch("filesHold", "Files shortcut", "Opening and closing", ["files shortcut timeout", "shelf", "close after", "seconds", "until closed"]))
        }
        if ids.contains("clipboard") {
            rows.append(.notch("clipboardHold", "Clipboard shortcut", "Opening and closing", ["clipboard shortcut timeout", "close after", "seconds", "until closed"]))
        }
        rows.append(.notch("hapticsOnHover", "Tap when the pointer reaches the notch", "Opening and closing", ["haptics", "force touch", "trackpad", "hover"]))
        rows.append(.notch("quiet", "Quiet the notch", "Focus", ["focus filter", "urgent activities"]))
        rows += registry.modules.map { module in
            .notch("module.\(module.id.rawValue)", module.name, "Modules", moduleKeywords[module.id] ?? [], detail: String(localized: module.summary))
        }
        rows.append(.notch("moduleOrder", "Module order", "Modules", ["move up", "move down", "reorder", "priority", "tray pages"]))
        rows.append(.notch("defaultPage", "Tray opens on", "Modules", ["first page", "default page", "tray page"]))
        if registry.underTheNotch {
            rows.append(.notch("showsUnderTheNotch", "Show the items macOS folds under the notch", "Under the notch", ["overflow", "folded items"]))
        }
        let styles = ["tray widgets", "gradient", "title only", "controls"]
        rows.append(.notch("trayLeading", "Left", "Tray widgets", ["left widget"] + styles))
        rows.append(.notch("trayTrailing", "Right", "Tray widgets", ["right widget"] + styles))
        rows += NotchSettingsShortcut.offered(for: ids).map { item in
            .notch("shortcut.\(item.key)", item.title, "Shortcuts", ["shortcut", "hotkey", "keyboard"])
        }
        return rows + registry.modules.compactMap(networkEntry)
    }

    /// A module's own options appear under its switch only while it runs.
    /// Index them there so their destination is available even before setup.
    private static let moduleKeywords: [ModuleID: [String]] = [
        "nowPlaying": ["music", "spotify", "track", "hide while paused", "tint from the artwork", "vivid colours", "visualizer", "missing album covers", "musicbrainz", "cover art archive"],
        "audioOutput": ["speaker", "headphones", "volume", "sound", "audio route"],
        "huds": ["volume", "brightness", "airpods", "beats", "bluetooth", "mac battery", "charging", "low battery", "disconnect", "banner duration"],
        "weather": [
            "temperature", "celsius", "fahrenheit", "location", "humidity", "precipitation", "uv index", "wind", "pressure", "cloud cover",
            "sunrise and sunset", "moon phase", "alerts", "rain", "snow", "icy conditions", "banner duration",
        ],
        "calendar": ["events", "join", "meetings", "calendar colour", "progress", "warn before an event starts", "banner duration"],
        "clipboard": [
            "recording", "pasteboard", "clear history", "revoke access", "rich text", "images", "recognize text", "file links",
            "delete after drag", "retention", "unpinned copies", "excluded apps", "bundle identifier",
        ],
        "shelf": ["files", "airdrop", "retention", "keep files for", "empty shelf", "drag and drop"],
        "agents": ["codex", "claude code", "agent hooks", "sessions", "working", "banner duration", "choose folder"],
    ]

    private static func networkEntry(_ module: NotchModuleEntry) -> SearchEntry? {
        let hosts = module.type.networkHosts
        guard !hosts.isEmpty else { return nil }
        let section: LocalizedStringResource = "Network access"
        return SearchEntry(
            id: "privacy.notchNetwork.\(module.id.rawValue)",
            titleKey: module.name,
            titleText: module.name.key,
            descriptionText: String(localized: NotchNetworkRows.explanation(for: module.id, hosts: hosts)),
            pane: .privacy,
            sectionKey: section,
            sectionText: section.key,
            keywords: ["notch", "network access", "\(module.name.key) network access", "internet", "privacy"] + hosts,
            property: nil
        )
    }
}

private extension SearchEntry {
    static func notch(
        _ row: String,
        _ title: LocalizedStringResource,
        _ section: LocalizedStringResource?,
        _ keywords: [String],
        detail: String? = nil
    ) -> Self {
        Self(
            id: "notch.\(row)",
            titleKey: title,
            titleText: title.key,
            descriptionText: detail,
            pane: .notch,
            sectionKey: section,
            sectionText: section?.key,
            keywords: ["notch"] + keywords,
            property: nil
        )
    }
}
