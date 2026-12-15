//
//  AppNavigationState.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Observation
import ThawCapture

/// The model for app-wide navigation.
@MainActor
@Observable
final class AppNavigationState {
    nonisolated enum SettingsDisclosure: Hashable {
        case layoutSpacers
        /// Layout's Options tab, which holds the settings you rarely change.
        case layoutOptions
        case layoutAppleItems
        /// Appearance's fill tabs, inside and behind the shape.
        case appearanceInsideShape
        case appearanceBehindShape
    }

    var isAppFrontmost = false
    var isSettingsPresented = false {
        didSet {
            if isSettingsPresented || oldValue {
                settingsPresentationID = nil
            }
            updateCaptureUIState()
        }
    }

    /// The section presented in the Rebrab Bar, including replacement while the Bar stays open.
    var presentedThawBarSection: MenuBarSectionName?

    /// Counts every show of the Rebrab Bar, including a replacement while it stays open, so a reused hosting graph can tell one
    /// presentation from the next.
    var thawBarPresentationID = 0

    var isThawBarPresented = false {
        didSet { updateCaptureUIState() }
    }

    /// One show of the Rebrab Bar, a replacement while it stays open included: a new presentation number, and presented.
    func beginThawBarPresentation() {
        thawBarPresentationID &+= 1
        isThawBarPresented = true
    }

    var isSearchPresented = false {
        didSet { updateCaptureUIState() }
    }

    var isLayoutEditorPresented = false {
        didSet { updateCaptureUIState() }
    }

    /// Simple Mode has no sidebar, so its capture state cannot use the full window's last pane.
    /// Seed from preferences for presentations that begin before view synchronization.
    var isSimpleModeSettings = Defaults.bool(forKey: .simpleMode) {
        didSet { updateCaptureUIState() }
    }

    /// Keep capture off for panes such as General and About so they do not light the recording indicator.
    /// This includes Appearance's background sampler; item-glyph demand uses
    /// MenuBarItemImageCache.NavigationStateSnapshot.liveCaptureScope instead.
    private var settingsConsumesCapture: Bool {
        // Simple Mode opens on the folded bar, which draws real glyphs.
        if isSimpleModeSettings {
            return true
        }
        return switch settingsNavigationIdentifier {
        case .menuBarLayout, .thawBar, .menuBarAppearance, .hotkeys:
            true
        default:
            false
        }
    }

    /// What the page shown in the settings process needs captured. The app reads the screen for
    /// it; nothing while no such process runs.
    var settingsProcessCapture = SettingsProcessCaptureDemand.none {
        didSet { updateCaptureUIState() }
    }

    var hasVisibleCaptureUI: Bool {
        isThawBarPresented || isSearchPresented || isLayoutEditorPresented
            || (isSettingsPresented && settingsConsumesCapture)
            || settingsProcessCapture.consumesCapture
    }

    private var settingsPresentationID: UUID?

    /// Captures running with no capture surface open, such as the picture of an item just opened
    /// from the Thaw Bar. They light the recording indicator outside Thaw. See OpenedItemRecapture.
    private var backgroundCaptureHolds = 0

    var hasCaptureUI: Bool {
        hasVisibleCaptureUI
            || (settingsPresentationID != nil && settingsConsumesCapture)
            || backgroundCaptureHolds > 0
    }

    /// Lets captures run until the matching endBackgroundCapture().
    func beginBackgroundCapture() {
        backgroundCaptureHolds += 1
        updateCaptureUIState()
    }

    func endBackgroundCapture() {
        backgroundCaptureHolds = max(0, backgroundCaptureHolds - 1)
        updateCaptureUIState()
    }

    func beginSettingsPresentation() -> UUID? {
        guard !isSettingsPresented, settingsPresentationID == nil else { return nil }
        let id = UUID()
        settingsPresentationID = id
        updateCaptureUIState()
        return id
    }

    func finishSettingsPresentation(_ id: UUID) {
        guard settingsPresentationID == id else { return }
        cancelSettingsPresentation()
    }

    func cancelSettingsPresentation() {
        settingsPresentationID = nil
        updateCaptureUIState()
    }

    private func updateCaptureUIState() {
        ScreenCapture.setCaptureUIActive(hasCaptureUI)
    }

    var requestedSettingsDisclosure: SettingsDisclosure?

    /// The section of the search result being opened, so a page with tabs opens the tab holding it.
    var requestedSettingsSection: String?

    /// The search result's row, scrolled to once its page and tab show.
    var requestedSettingsRow: String?

    /// The row flashing after a search scrolled to it.
    var highlightedSettingsRow: String?

    /// AppState selects About after window construction; the pane consumes this upgrade request by presenting the changelog.
    var isWhatsNewRequested = false

    var settingsNavigationIdentifier: SettingsNavigationIdentifier = .general {
        didSet {
            // A search sets its section after the page, so only a section left from another page is dropped.
            if settingsNavigationIdentifier != oldValue {
                requestedSettingsSection = nil
            }
            store.set(settingsNavigationIdentifier.rawValue, forKey: Defaults.Key.lastSettingsPane.rawValue)
            // Which pane is showing decides whether capture is on, so moving
            // from General to Layout has to re-evaluate without a window toggle.
            updateCaptureUIState()
        }
    }

    /// Where the last pane is kept: Rebrab's defaults, or a test's own store (#217).
    @ObservationIgnored private let store: UserDefaults

    init(store: UserDefaults = Defaults.store) {
        self.store = store
        updateCaptureUIState()
        // Restore the full window's last pane for returning from Simple Mode; init assignment does not persist via didSet.
        // Ignore panes no longer in the sidebar so selection and detail stay connected.
        if let rawValue = store.string(forKey: Defaults.Key.lastSettingsPane.rawValue), let pane = SettingsNavigationIdentifier(storedValue: rawValue), SettingsSidebarPanes.all.contains(pane) {
            settingsNavigationIdentifier = pane
        }
        // Panes hidden by the old customizable sidebar show again.
        store.removeObject(forKey: Defaults.Key.hiddenSidebarPanes.rawValue)
    }
}
