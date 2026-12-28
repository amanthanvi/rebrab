//
//  LiveActivitiesNote.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Live Activities belong to macOS, and Rebrab changes nothing about them. This says what Apple offers and links to it.
struct LiveActivitiesNote: View {
    /// macOS 27.3 added a switch for each app and Hide in an activity's menu.
    private static let hasSwitches = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    )

    /// Apple's page has no locale in its address, so it opens in the reader's own language.
    static let supportURL = URL(string: "https://support.apple.com/120684")

    var hasSwitches = Self.hasSwitches

    static func text(hasSwitches: Bool) -> LocalizedStringResource {
        hasSwitches
            ? "macOS manages Live Activities. Choose which apps show them in System Settings › Menu Bar."
            : "macOS manages Live Activities. Choosing which apps show them on this Mac needs macOS 27.3 or later."
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ThawSpacing.compact) {
            Image(systemName: "info.circle")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
                Text(Self.text(hasSwitches: hasSwitches))
                    .fixedSize(horizontal: false, vertical: true)
                if let url = Self.supportURL {
                    Link(destination: url) {
                        Text("How Live Activities work on Mac")
                            .underline(pattern: .dot)
                    }
                    .buttonStyle(.plain)
                    .help("Opens Apple Support in your browser")
                }
            }
        }
        .font(ThawType.detail)
        .foregroundStyle(ThawInk.supporting)
        .settingsSearchAnchor("layout.liveActivities")
    }
}

#if DEBUG
    #Preview("Live Activities note") {
        ThawForm {
            ThawSection {
                LiveActivitiesNote(hasSwitches: true)
                LiveActivitiesNote(hasSwitches: false)
            }
        }
    }
#endif
