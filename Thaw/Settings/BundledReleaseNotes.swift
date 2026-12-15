//
//  BundledReleaseNotes.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// In a manual-update build, What's New never consults the network or a cached copy from a different release.
enum BundledReleaseNotes {
    static let installed = load(
        from: Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
        version: Constants.versionString
    )

    static func load(from url: URL?, version: String) -> ChangelogDocument.Release? {
        guard let url, url.isFileURL, let markdown = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return ChangelogDocument.parse(markdown).releases.first {
            $0.version == version && (!$0.sections.isEmpty || !$0.intro.isEmpty)
        }
    }
}

struct BundledReleaseNotesView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThawSpacing.section) {
                HStack(spacing: ThawSpacing.inset) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: ThawSpacing.tight) {
                        Text("What’s new in \(Constants.displayName) \(Constants.versionString)")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        if let facts = BundledReleaseNotes.installed?.facts {
                            Text(verbatim: facts).foregroundStyle(.secondary)
                        }
                    }
                }
                if let release = BundledReleaseNotes.installed {
                    ForEach(Array(release.intro.enumerated()), id: \.offset) { _, block in
                        content(block)
                    }
                    ForEach(Array(release.sections.enumerated()), id: \.offset) { _, section in
                        sectionView(section)
                    }
                } else {
                    Text("The release notes for this version are missing. You can read them on GitHub.")
                }
                Divider()
                Link("Releases on GitHub", destination: Constants.releasesURL)
            }
            .textSelection(.enabled)
            .frame(maxWidth: 640, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 400, minHeight: 340)
    }

    private func sectionView(_ section: ChangelogDocument.Section) -> some View {
        VStack(alignment: .leading, spacing: ThawSpacing.inset) {
            Text(verbatim: section.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(section.themes.enumerated()), id: \.offset) { _, theme in
                if let title = theme.title {
                    Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
                }
                ForEach(Array(theme.bullets.enumerated()), id: \.offset) { _, block in
                    content(block)
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ block: ChangelogDocument.Block) -> some View {
        switch block {
        case .text(let text):
            Text(text)
        case .callout(let callout):
            VStack(alignment: .leading, spacing: ThawSpacing.tight) {
                Text(callout.kind.localized).font(.headline)
                ForEach(Array(callout.parts.enumerated()), id: \.offset) { _, part in
                    switch part {
                    case .paragraph(let text), .bullet(let text):
                        Text(text)
                    }
                }
            }
            .padding()
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
