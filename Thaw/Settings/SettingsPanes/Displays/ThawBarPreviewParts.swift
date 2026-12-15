//
//  ThawBarPreviewParts.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI
import ThawUI

/// The backdrop the preview bar sits on: the colour sampled from that display's menu bar, as the
/// Layout bars use. The template and a disconnected display have no sample and get a neutral fill.
struct ThawBarPreviewStage<Content: View>: View {
    @Environment(AppState.self) private var appState
    let displayID: CGDirectDisplayID?
    @ViewBuilder let content: Content

    private let minHeight: CGFloat = 120
    /// Room between the bar and the stage edge, so the backdrop shows all around.
    private let margin: CGFloat = 28

    var body: some View {
        content
            .padding(margin)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background {
                if let sample = displayID.flatMap({ appState.menuBarManager.averageColors[$0]?.color }) {
                    Rectangle().fill(Color(cgColor: sample))
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: ThawRadius.control, style: .continuous))
    }
}

/// What the preview shows, and the control that opens the real bar.
struct ThawBarPreviewFooter: View {
    @Environment(AppState.self) private var appState
    let useThawBar: Bool
    let displayID: CGDirectDisplayID?
    var alwaysHiddenOnly = false
    /// Whether the preview lists the Visible part (MB-SB-011), which it can't read as the bar does.
    var listsVisibleItems = false

    /// The preview button opens the section that uses the bar without enabling Hidden.
    var sectionToOpen: MenuBarSection.Name {
        alwaysHiddenOnly ? .alwaysHidden : .hidden
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
            HStack(alignment: .firstTextBaseline, spacing: ThawSpacing.inset) {
                caption
                Spacer(minLength: ThawSpacing.base)
                openControl
            }
            if listsVisibleItems {
                Text("The preview lists the Visible items as candidates. It can't tell which ones macOS has folded or isn't drawing, so the live Bar may differ.")
                    .font(ThawType.caption)
                    .foregroundStyle(ThawInk.supporting)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var caption: some View {
        Text(captionText)
            .font(ThawType.caption)
            .foregroundStyle(ThawInk.supporting)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var captionText: LocalizedStringKey {
        if let displayID, displayIsConnected(displayID) {
            if alwaysHiddenOnly {
                return "Preview uses the current Always Hidden section. Open the real \(Constants.displayName) Bar to use it."
            }
            return useThawBar
                ? "Preview uses the current hidden section. Open the real \(Constants.displayName) Bar to use it."
                : "Preview uses the current hidden section. The \(Constants.displayName) Bar is off on this display."
        }
        return alwaysHiddenOnly
            ? "Preview uses the current Always Hidden section. The real \(Constants.displayName) Bar opens on a connected display."
            : "Preview uses the current hidden section. The real \(Constants.displayName) Bar opens on a connected display."
    }

    @ViewBuilder
    private var openControl: some View {
        if let displayID, displayIsConnected(displayID) {
            if useThawBar || alwaysHiddenOnly {
                Button("Open \(Constants.displayName) Bar") {
                    openThawBar(on: displayID)
                }
                .buttonStyle(.settingsGlass)
            } else {
                Button("Turn On & Open") {
                    enableAndOpen(on: displayID)
                }
                .buttonStyle(.settingsGlass)
            }
        } else if displayID != nil {
            // Disconnected display: explain rather than claim to open.
            Text("Reconnect this display to open the \(Constants.displayName) Bar.")
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)
        } else {
            // Template: no display to open on.
            Text("Pick a connected display to open the \(Constants.displayName) Bar.")
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)
        }
    }

    private func openThawBar(on displayID: CGDirectDisplayID) {
        ThawBarSettingsLink.openBar(
            sectionToOpen,
            on: displayID,
            settings: appState.settings.displaySettings,
            show: ThawBarSettingsLink.showsBar(of: appState)
        )
    }

    /// Enables the Thaw Bar on the display, then opens it. Mirrors what the
    /// "Use Thaw Bar" toggle does, so the preview never enables silently: the
    /// control says "Enable" out loud.
    private func enableAndOpen(on displayID: CGDirectDisplayID) {
        guard let uuid = Bridging.getDisplayUUIDString(for: displayID) else {
            return
        }
        appState.settings.displaySettings.updateConfiguration(forDisplayUUID: uuid) {
            $0.withUseThawBar(true)
        }
        openThawBar(on: displayID)
    }

    private func displayIsConnected(_ displayID: CGDirectDisplayID) -> Bool {
        NSScreen.screens.contains(where: { $0.displayID == displayID })
    }
}

/// The break between a preview's Hidden and Visible parts.
struct ThawBarPreviewDivider: View {
    let isVertical: Bool
    let height: CGFloat

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.3))
            .frame(width: isVertical ? 1 : nil, height: isVertical ? max(12, height * 0.5) : 1)
    }
}

// MARK: - What the preview lists

/// The preview's sourcing, which is the bar's: kept here so ThawBarPreview stays inside its SwiftLint length.
extension ThawBarPreview {
    /// Only a Hidden preview of a display whose Bar is on and says Hidden and Visible lists the Visible part.
    static func listsVisibleItems(in section: MenuBarSection.Name, contents: ThawBarContents, useThawBar: Bool) -> Bool {
        section == .hidden && ThawBarContents.effective(contents, useThawBar: useThawBar) == .hiddenAndVisible
    }

    /// What an empty preview says. In the settings process, until the app's item cache arrives, nothing has been mirrored
    /// yet, so it says it is waiting rather than that the section is empty (#289). mirror is nil in the app.
    static func emptyMessage(for section: MenuBarSection.Name, mirror: SettingsItemsMirror?) -> LocalizedStringResource {
        if let mirror, !mirror.hasShownCache {
            return "Waiting for Rebrab…"
        }
        return section == .alwaysHidden
            ? "Nothing in Always Hidden to preview. Drag items into Always Hidden in Layout to see them here."
            : "Nothing in Hidden to preview. Drag items into Hidden in Layout to see them here."
    }

    /// The display whose folds a preview reads: the edited display while it is connected, and none for the new-display template or a
    /// display that isn't connected, which have no folds.
    static func foldScope(of displayID: CGDirectDisplayID?) -> CGDirectDisplayID? {
        displayID.flatMap { NSScreen.screen(for: $0) == nil ? nil : $0 }
    }

    /// The preview's items: the live bar's rule, with its lock guard and screening, for the items' display.
    static func items(in section: MenuBarSection.Name, itemManager: MenuBarItemManager, appState: AppState) -> [MenuBarItem] {
        listing(in: section, itemManager: itemManager, appState: appState, contents: .hidden, on: appState.itemManager.itemDisplayID).all
    }

    /// The same, as the two parts the bar draws. `contents` is the choice already made for the previewed display, which may be the
    /// template's or a display that isn't connected, so it isn't read from a display's settings here. `displayID` is the edited
    /// display's, the scope of the folds: nil for the template or a display that isn't connected, which have none. The withhold
    /// looks at the Bar's display, the cache's and every connected display, whatever the scope. (The settings process never learns the folds, so it lists candidates; the footer says so.)
    static func listing(
        in section: MenuBarSection.Name,
        itemManager: MenuBarItemManager,
        appState: AppState,
        contents: ThawBarContents,
        on displayID: CGDirectDisplayID? = nil,
        screens: [CGRect]? = nil,
        isSettingsProcess: Bool = SettingsProcessApp.isRequested,
        presentationID: UUID? = nil
    ) -> ThawBarListing {
        ThawBarItems.items(
            in: section,
            itemManager: itemManager,
            menuBarManager: appState.menuBarManager,
            presence: appState.nativeOverflowPresence,
            on: displayID,
            contents: contents,
            screens: screens,
            isSettingsProcess: isSettingsProcess,
            presentationID: presentationID
        )
    }

    /// The listing the preview draws for the display being edited: its folds are those of that display while it is connected
    /// (`foldScope(of:)`), and none for the template or a display that isn't connected.
    static func listing(
        in section: MenuBarSection.Name,
        itemManager: MenuBarItemManager,
        appState: AppState,
        contents: ThawBarContents,
        editing displayID: CGDirectDisplayID?,
        isSettingsProcess: Bool = SettingsProcessApp.isRequested,
        presentationID: UUID? = nil
    ) -> ThawBarListing {
        listing(
            in: section,
            itemManager: itemManager,
            appState: appState,
            contents: contents,
            on: foldScope(of: displayID),
            isSettingsProcess: isSettingsProcess,
            presentationID: presentationID
        )
    }
}
