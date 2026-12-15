//
//  ThawUIWords+Pages.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

// MARK: - What's New

nonisolated extension ChangelogDocument.Callout.Kind {
    var localized: LocalizedStringResource {
        switch self {
        case .note: "Note"
        case .tip: "Tip"
        case .important: "Important"
        case .warning: "Warning"
        case .caution: "Caution"
        }
    }
}

// MARK: - About

extension AboutStrings {
    static let thaw = AboutStrings(
        tagline: "The open source menu bar manager for macOS",
        versionLabel: { version, build, commit in "Version \(version), build \(build), commit \(commit)" },
        copied: "Copied",
        copyHelp: "Copy the version, build and commit for a bug report",
        copyLabel: "Copy version information",
        whatsNew: "What’s New",
        reportBug: "Report a Bug",
        more: "More about \(Constants.displayName)",
        sourceCode: "Source Code",
        credits: "Credits",
        support: "Support Rebrab"
    )
}

// MARK: - Acknowledgements

extension AcknowledgementsStrings {
    static let thaw = AcknowledgementsStrings(
        credits: "Credits",
        origins: "Origins",
        licenses: "Licenses",
        older: "Older",
        thanks: "Thank you to everyone who contributes code, documentation, and translations to Rebrab.",
        contributors: "Contributors",
        translators: "Translators",
        contribute: "Contribute",
        helpTranslate: "Help translate"
    )
}

extension AcknowledgementsContent {
    /// Parsing the RTF is not free, so the result is kept for the process's life.
    private static let notices = AcknowledgementsDocument.load(
        from: Bundle.main.url(forResource: "Acknowledgements", withExtension: "rtf")
    )

    static var thaw: AcknowledgementsContent {
        AcknowledgementsContent(
            contributeURL: Constants.repositoryURL,
            translateURL: nil,
            contributorsURL: Constants.contributorsURL,
            translatorsURL: Constants.translatorsURL,
            origins: [
                AcknowledgementEntry(
                    detail: Text("\(Constants.displayName) is a modified version of Thaw by Toni Förster and the Thaw contributors, licensed under the GNU GPLv3. Rebrab changed its name and icons and replaced its closed-source menu bar component."),
                    url: Constants.thawRepositoryURL
                ),
                AcknowledgementEntry(
                    detail: Text("Thaw has its origins in Ice by Jordan Baird, licensed under the GNU GPLv3. Thank you for where it started."),
                    url: Constants.iceRepositoryURL
                ),
                AcknowledgementEntry(
                    detail: Text("Live system readings (CPU, Wi-Fi, battery) and the multi-item status bar publishing pattern are adapted from Barometer by mackid1993, licensed under the GNU GPLv3. Used with permission."),
                    url: URL(string: "https://github.com/mackid1993/Barometer")
                ),
            ] + NotchSuiteController.acknowledgements().map { AcknowledgementEntry(detail: Text($0.text), url: $0.url) },
            licenses: .document(notices, unavailable: "\(Constants.displayName) couldn’t load the bundled acknowledgements document.")
        )
    }
}
