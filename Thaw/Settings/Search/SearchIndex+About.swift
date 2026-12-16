//
//  SearchIndex+About.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

nonisolated extension SearchIndex {
    // MARK: About Settings

    static let aboutEntries: [SearchEntry] = [
        SearchEntry(
            id: "about.releases",
            title: "Check for Updates…",
            descriptionText: String(localized: "Open the More menu in About to check for updates, choose a channel or download a verified disk image."),
            pane: .about,
            keywords: ["update", "check", "version", "release", "download", "manual", "channel", "stable", "preview", "beta", "github"],
            property: nil
        ),
        SearchEntry(
            id: "about.replayOnboarding",
            title: "Show welcome screens again",
            descriptionText: String(localized: "Review the feature tour and permission setup again."),
            pane: .about,
            keywords: ["onboarding", "replay", "tour", "welcome", "setup", "permissions", "intro"],
            property: nil
        ),
    ]
}
