//
//  AppDelegate+AppRoutes.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

extension AppDelegate {
    /// Runs the routes that act on the app's own panels and settings rather than on one menu bar item.
    /// Only dispatchAuthorizedRoute calls it, after the Settings URI switch and the sender check.
    func dispatchAppRoute(_ route: SettingsURIRoute, sender: String) {
        switch route {
        case .toggleThawBar:
            // It saves the active display's Thaw Bar setting.
            HotkeyAction.enableThawBar.perform(appState: appState)
        case let .searchPrefilled(query):
            // The layout applies to this showing only; the saved one is untouched. A link with no text opens
            // an empty field, not the remembered query.
            let layout = query.layout.flatMap { SearchPresentation(rawValue: $0.rawValue) }
            // Checked when the link was let in, and again here: Search with text lists hidden items (MB-REV-016).
            guard !appState.menuBarManager.isZenModeActive else {
                appState.diagLog.info("Settings URI: route=search-prefilled outcome=refused reason=zen-active")
                return
            }
            appState.diagLog.info("Settings URI: route=search-prefilled outcome=opened")
            appState.menuBarManager.searchPanel.show(query: query.text, presentation: layout)
        default:
            break
        }
    }
}
