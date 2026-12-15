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
            title: "Releases on GitHub",
            descriptionText: String(localized: "Open the More menu in About to find new versions and download updates."),
            pane: .about,
            keywords: ["update", "check", "version", "release", "download", "manual"],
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
