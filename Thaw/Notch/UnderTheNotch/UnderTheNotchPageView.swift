//
//  UnderTheNotchPageView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import NotchCoreUI
import SwiftUI

/// The "Under the notch" page (NS-SURF-019): the Visible items macOS has folded behind its » on the main display, each
/// with the app's icon (or, with Screen Recording already allowed, Rebrab's own picture of a stable item), its name and
/// its app. A row's click shows where to open it and, when that hides it alone, Move to Hidden. The view draws only
/// what the suite reads for it: it makes no Accessibility, capture or bar call of its own.
struct UnderTheNotchPageView: View {
    weak var suite: NotchSuiteController?
    @Environment(\.notchDisplayID) private var displayID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The page's own read: asked as it appears.
    @State private var read = UnderTheNotchRules.PageRead.notAsked
    /// The row whose note is open.
    @State private var opened: String?

    var body: some View {
        let content = suite?.underTheNotchContent(displayID: displayID, read: read) ?? .cantRead
        // Once per body, for every row: a revocation takes the pictures away at the next recompute.
        let granted = suite?.underTheNotchPictureGranted() ?? false
        Group {
            switch content {
            case let .rows(rows, more):
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { row in
                            rowView(row, granted: granted)
                        }
                        if more > 0 {
                            Text(Self.moreText(more))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            default:
                Text(Self.message(for: content))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: content.logLine, initial: true) { _, line in
            UnderTheNotchRules.log(line)
        }
        .onAppear {
            suite?.underTheNotchDidAppear()
            read = suite?.requestUnderTheNotchRead() ?? .unavailable
        }
        .onDisappear {
            suite?.underTheNotchDidDisappear()
        }
    }

    /// The text of a state with no rows (plan §1).
    static func message(for content: UnderTheNotchRules.Content) -> String {
        switch content {
        case let .hidingUnavailable(reason):
            String(localized: "\(Constants.displayName) can’t read the menu bar now: \(reason)")
        case .notMainDisplay:
            String(localized: "\(Constants.displayName) reads the menu bar of the main display only.")
        case .barHidden:
            String(localized: "The menu bar is hidden.")
        case .everythingFits:
            String(localized: "Everything fits: macOS has folded no items on this display.")
        case .loading:
            String(localized: "Reading the menu bar…")
        case .foldedButUnnamed:
            String(localized: "macOS has folded items \(Constants.displayName) can’t name or show here. Open them from the » in the menu bar.")
        case .rows, .cantRead:
            String(localized: "\(Constants.displayName) can’t read the menu bar right now.")
        }
    }

    @ViewBuilder
    private func rowView(_ row: UnderTheNotchRules.Row, granted: Bool) -> some View {
        let isOpen = opened == row.id
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    opened = isOpen ? nil : row.id
                }
            } label: {
                HStack(spacing: 8) {
                    picture(row.item, granted: granted)
                        .frame(width: 22, height: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.item.displayName)
                            .lineLimit(1)
                        Text(row.item.sourceApplication?.localizedName ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(Self.accessibilityLabel(name: row.item.displayName, app: row.item.sourceApplication?.localizedName)))
            if isOpen {
                note(row)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .padding(.vertical, 4)
    }

    /// "N more items macOS folded that Rebrab can’t name or show here.", with "1 more item" for one.
    static func moreText(_ count: Int) -> String {
        String(localized: "\(count) more items macOS folded that \(Constants.displayName) can’t name or show here.")
    }

    /// "<name>, <app>, folded by macOS", for VoiceOver.
    static func accessibilityLabel(name: String, app: String?) -> String {
        if let app, !app.isEmpty {
            return String(localized: "\(name), \(app), folded by macOS")
        }
        return String(localized: "\(name), folded by macOS")
    }

    private func note(_ row: UnderTheNotchRules.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(HostedPressRule.overflowMenuNoteText)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if let suite, suite.underTheNotchOffersMove(row.item) {
                    Button("Move to Hidden") {
                        Task { @MainActor in
                            await suite.moveUnderTheNotchItemToHidden(row.item)
                        }
                    }
                }
                Button("Open Layout Settings…") {
                    guard let appState = suite?.appState else { return }
                    MenuBarSearchItemActions.openSettings(appState: appState)
                }
            }
            .controlSize(.small)
        }
        .padding(.leading, 30)
    }

    @ViewBuilder
    private func picture(_ item: MenuBarItem, granted: Bool) -> some View {
        if let appState = suite?.appState,
           let image = OverflowFallbackIcon.resolvedImage(for: item, section: .visible, appState: appState, capturedImage: suite?.underTheNotchPicture(for: item, granted: granted))
        {
            image.swiftUIImage
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "questionmark.square.dashed")
                .foregroundStyle(.secondary)
        }
    }
}
