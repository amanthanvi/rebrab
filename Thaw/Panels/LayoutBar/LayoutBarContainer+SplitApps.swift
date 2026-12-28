//
//  LayoutBarContainer+SplitApps.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

extension LayoutBarContainer {
    /// macOS hides an app as a whole, so an item of a split app can be on the bar or off it
    /// whatever its section says. A Visible item that is off the bar is dimmed so Layout does
    /// not claim otherwise.
    func markSplitApps(in views: [LayoutBarArrangedView], appState: AppState) {
        let itemsByApp = appState.itemManager.itemsByApp()
        for case let view as LayoutBarItemView in views {
            let override = appState.itemManager.appWideOverride(
                for: view.item,
                among: itemsByApp[view.item.tag.namespace],
                appState: appState
            )
            view.alphaValue = override?.isOffTheBar == true ? 0.4 : 1
            view.appWideOverride = override
        }
    }
}
