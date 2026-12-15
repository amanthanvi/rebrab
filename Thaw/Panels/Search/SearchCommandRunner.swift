//
//  SearchCommandRunner.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import ThawUI

/// Lists and runs the command rows of the search panel.
@MainActor
enum SearchCommandRunner {
    private static let diagLog = DiagLog(category: "SearchCommandRunner")

    /// Every command search can offer now: the saved profiles while profiles are on, the actions, and apps.
    static func commands(appState: AppState, apps: [SearchCommand]) -> [SearchCommand] {
        var commands = [SearchCommand]()
        if ProfilesFeature.isOnInDefaults {
            commands += SearchCommand.profileCommands(appState.profileManager.profiles, activeID: appState.profileManager.activeProfileID)
        }
        return commands + SearchCommand.actionCommands + SearchCommand.notchCommands(appState.notchSuite.menuCommands)
            + SearchCommand.notchTourCommands(suiteRuns: appState.notchSuite.isRunning)
            + SearchCommand.notchScopeCommands(appState.notchSuite.searchProviders) + apps
    }

    static func run(_ command: SearchCommand, appState: AppState) async {
        switch command.kind {
        case let .applyProfile(id):
            do {
                try await appState.profileManager.applyProfileAwaitingLayout(id: id, to: appState, origin: .manual(.search))
            } catch {
                diagLog.error("Cannot apply profile from search: \(error)")
                RebrabHUD.show(symbol: "exclamationmark.triangle", text: "Couldn't apply \(command.title)")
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
