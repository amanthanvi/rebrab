//
//  AppState+SettingsProcess.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import AppKit

extension AppState {
    @TaskLocal static var settingsProcessHostForTesting: SettingsProcessHost?

    /// Shows Settings, What's New or the welcome in the settings process when the window runs there.
    /// False for other windows, and while the app's own copy is open: once Settings moves here
    /// for a page only the app shows, it stays until it closes.
    func showsInSettingsProcess(
        _ id: ThawWindowIdentifier,
        isOpenHere: Bool,
        host: SettingsProcessHost? = nil,
        openInApp: (@MainActor (ThawWindowIdentifier, Bool) -> Void)? = nil
    ) -> Bool {
        guard let pane = settingsProcessPane(for: id) else { return false }
        let targetHost = host ?? settingsProcessHost
        guard !isOpenHere else {
            targetHost.didPresentInApp(pane: pane)
            return false
        }
        let replayedWelcome = id == .permissions && replayRequested
        let shown = targetHost.show(
            pane: pane,
            simpleMode: settings.general.simpleMode,
            fallbackInApp: { [weak self] in
                self?.openDeferredTargetInApp(id, pane: pane, replayWelcome: replayedWelcome, openInApp: openInApp)
            }
        )
        if shown, Self.launchesForTesting == nil {
            // Callers make the app regular for its window first; the settings process has its own Dock icon.
            restoreAccessoryPolicyIfUnused()
        }
        if shown, id == .permissions {
            // The target tells the process to replay the welcome.
            replayRequested = false
        }
        return shown
    }

    /// In the settings process, opens a window the app sent: one of SettingsProcessRoute.windowTargets.
    func openSettingsProcessWindow(_ target: String) {
        switch target {
        case SettingsProcessRoute.whatsNew:
            openWindow(.whatsNew)
        case SettingsProcessRoute.welcomeAgain:
            replayRequested = true
            openWindow(.permissions)
        default:
            openWindow(.permissions)
        }
    }

    /// What the settings process opens for a window, or nil for one only the app has.
    private func settingsProcessPane(for id: ThawWindowIdentifier) -> String? {
        switch id {
        case .settings: navigationState.settingsNavigationIdentifier.rawValue
        case .whatsNew: SettingsProcessRoute.whatsNew
        case .permissions where pendingAccessRecovery: nil
        case .permissions: replayRequested ? SettingsProcessRoute.welcomeAgain : SettingsProcessRoute.permissions
        default: nil
        }
    }

    /// What the app does when the settings process asks.
    func settingsProcessAppSide() -> SettingsProcessHost.AppSide {
        SettingsProcessHost.AppSide(
            reloadSettings: { [weak self] in self?.settings.loadStoredValues() },
            openInApp: { [weak self] pane in self?.openSettingsInApp(pane: pane) },
            pageChanged: { [weak self] pane in
                if let identifier = SettingsNavigationIdentifier(storedValue: pane) {
                    self?.navigationState.settingsNavigationIdentifier = identifier
                }
            },
            quit: { ApplicationTermination.request() },
            selectSearchResult: { [weak self] entry in
                guard let self else { return }
                SettingsSearchNavigation.request(entry, navigationState: navigationState)
            },
            features: SettingsLinkFeatures.app(self)
        )
    }

    /// Restores the originally requested in-app window (and welcome replay intent) when a deferred reopen falls back.
    private func openDeferredTargetInApp(
        _ id: ThawWindowIdentifier,
        pane: String,
        replayWelcome: Bool,
        openInApp: (@MainActor (ThawWindowIdentifier, Bool) -> Void)?
    ) {
        if id == .settings, let identifier = SettingsNavigationIdentifier(storedValue: pane) {
            navigationState.settingsNavigationIdentifier = identifier
        }
        if id == .permissions, replayWelcome {
            replayRequested = true
        }
        if let openInApp {
            openInApp(id, false)
        } else {
            openWindow(id, allowSettingsProcess: false)
        }
    }

    /// A pane or window target the settings process handed back (or fell back to on parent-auth refusal).
    func openSettingsInApp(
        pane: String,
        open: ((ThawWindowIdentifier) -> Void)? = nil
    ) {
        settingsProcessHost.didPresentInApp(pane: pane)
        let performOpen: (ThawWindowIdentifier) -> Void = open ?? { [self] id in
            self.openWindow(id, allowSettingsProcess: false)
        }
        switch pane {
        case SettingsProcessRoute.whatsNew:
            performOpen(.whatsNew)
        case SettingsProcessRoute.welcomeAgain:
            replayRequested = true
            performOpen(.permissions)
        case SettingsProcessRoute.permissions:
            performOpen(.permissions)
        default:
            if let identifier = SettingsNavigationIdentifier(storedValue: pane) {
                navigationState.settingsNavigationIdentifier = identifier
            }
            performOpen(.settings)
        }
    }
}
