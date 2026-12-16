//
//  ThawAboutPane.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The shared About page. Its copyright line and Credits say Rebrab is a
/// modified version of Thaw, which began as Ice (GPL-3.0 §5).
struct ThawAboutPane: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let appState = appState
        AboutSettingsPane(
            appName: Constants.displayName,
            version: AboutVersionDetails(
                version: Constants.versionString,
                build: Constants.buildString,
                commit: Constants.commitString,
                report: Constants.buildDescription
            ),
            links: AboutLinks(
                sourceCode: Constants.repositoryURL,
                reportBug: Constants.issuesURL,
                support: nil
            ),
            moreMenu: [
                [
                    AboutMenuItem("Check for Updates…", systemImage: "arrow.triangle.2.circlepath") { UpdateCenter.shared.show(checkNow: true) },
                    AboutMenuItem("Releases on GitHub", systemImage: "arrow.down.circle", url: Constants.releasesURL),
                    AboutMenuItem("Frequent Issues", systemImage: "questionmark.circle", url: Constants.frequentIssuesURL),
                    AboutMenuItem("Show Welcome Screens Again", systemImage: "hand.wave") { appState.replayOnboarding() },
                ],
                [
                    AboutMenuItem("Thaw, which Rebrab is based on", systemImage: "arrow.branch", url: Constants.thawRepositoryURL),
                    AboutMenuItem("Ice, where Thaw began", systemImage: "arrow.branch", url: Constants.iceRepositoryURL),
                ],
            ],
            copyright: Text(Constants.copyrightString),
            strings: .thaw,
            showWhatsNew: { appState.openWindow(.whatsNew) },
            showCredits: { appState.openWindow(.acknowledgements) }
        )
        .modifier(UpdateBeforeReporting())
    }
}
