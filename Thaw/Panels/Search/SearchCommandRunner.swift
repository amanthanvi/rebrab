//
//  SearchCommandRunner.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import ThawModuleKit
import ThawUI

/// Lists and runs the command rows of the search panel.
@MainActor
enum SearchCommandRunner {
    private static let diagLog = DiagLog(category: "SearchCommandRunner")

    /// Every command search can offer now: the saved profiles while profiles are on, the actions, and apps.
    static func commands(appState: AppState, apps: [SearchCommand]) -> [SearchCommand] {
        var commands = [SearchCommand]()
        if appState.profilesFeature.isOn, ProfilesFeature.isOnInDefaults {
            commands += SearchCommand.profileCommands(appState.profileManager.profiles, activeID: appState.profileManager.activeProfileID)
        }
        if !appState.menuBarManager.isZenModeActive {
            commands += SearchCommand.automationCommands(ProfileSwitchAnnouncer.triggerActions)
        }
        return commands + SearchCommand.actionCommands + SearchCommand.notchScopeCommands(appState.notchSuite.searchProviders)
            + SearchCommand.notchTourCommands(suiteRuns: appState.notchSuite.isRunning)
            + SearchCommand.notchCommands(appState.notchSuite.menuCommands) + apps
    }

    static func run(_ command: SearchCommand, appState: AppState) async {
        guard !ScreenLock.isLocked else { return }
        switch command.kind {
        case let .applyProfile(id):
            await applyProfile(id, title: command.title, appState: appState)
        case let .runAutomation(choice):
            let sent = runAutomation(
                choice,
                available: ProfileSwitchAnnouncer.triggerActions,
                zen: appState.menuBarManager.isZenModeActive,
                send: ProfileSwitchAnnouncer.runTrigger
            )
            if !sent {
                RebrabHUD.show(symbol: "exclamationmark.triangle", text: "This automation is no longer available.")
            }
        case let .run(action):
            run(action, appState: appState)
        case let .notchCommand(id):
            // Looked up again, so a module that stopped since the list was made runs nothing.
            appState.notchSuite.menuCommands.first { $0.id == id }?.perform()
        case .showNotchTour:
            // The panel has closed by now (MenuBarSearchPanel.run(_:)); the tour waits until it's gone.
            await appState.notchSuite.showTourFromSearch()
        case .notchScope, .notchResult:
            // The panel runs these itself: they need the scope it has entered (see MenuBarSearchPanel.run(_:)).
            break
        case let .openApp(url):
            do {
                try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                diagLog.error("Cannot open \(url.lastPathComponent) from search: \(error)")
                RebrabHUD.show(symbol: "exclamationmark.triangle", text: "Couldn't open \(command.title)")
            }
        }
    }

    private static func applyProfile(_ id: UUID, title: String, appState: AppState) async {
        guard appState.profilesFeature.isOn, ProfilesFeature.isOnInDefaults,
              appState.profileManager.profiles.contains(where: { $0.id == id && $0.name == title }) else {
            RebrabHUD.show(symbol: "exclamationmark.triangle", text: "This profile is no longer available.")
            return
        }
        do {
            try await appState.profileManager.applyProfileAwaitingLayout(id: id, to: appState, origin: .manual(.search))
        } catch {
            diagLog.error("Cannot apply profile from search: \(error)")
            RebrabHUD.show(symbol: "exclamationmark.triangle", text: "Couldn't apply \(title)")
        }
    }

    /// A module restart, edit, pause or Zen can revoke the invitation while the panel closes.
    static func runAutomation(
        _ choice: TriggerRunChoice,
        available: [TriggerRunChoice],
        zen: Bool,
        send: (TriggerRunChoice) -> Bool
    ) -> Bool {
        !zen && available.contains(choice) && send(choice)
    }

    /// The two actions with no hotkey open a window or an overlay of their own; the rest are the hotkeys'.
    private static func run(_ action: SettingsURIAction, appState: AppState) {
        switch action {
        case .openSettings:
            appState.activate(withPolicy: appState.userWindowActivationPolicy)
            appState.openWindow(.settings)
        case .itemHints:
            appState.itemHints.toggle()
        default:
            action.hotkeyAction?.perform(appState: appState)
        }
    }
}
