//
//  SettingsPaneHistory.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Observation

/// Back and forward through the panes visited in this window, like a
/// browser, so a detour to check one setting is one click back (SET-003).
@MainActor
@Observable
final class SettingsPaneHistory {
    private(set) var back: [SettingsNavigationIdentifier] = []
    private(set) var forward: [SettingsNavigationIdentifier] = []
    /// The pane a history move is going to. The window reports the change a
    /// view update later, after the move has returned, so it's recognised by
    /// where it lands, not by a flag set only while the move runs.
    private var arriving: SettingsNavigationIdentifier?

    /// The window's pane changed: a visit, unless it's the arrival of a move
    /// back or forward.
    func noteChange(from previous: SettingsNavigationIdentifier, to current: SettingsNavigationIdentifier) {
        if let arriving {
            self.arriving = nil
            if current == arriving { return }
        }
        record(leaving: previous)
    }

    func record(leaving pane: SettingsNavigationIdentifier) {
        back.append(pane)
        if back.count > 50 {
            back.removeFirst()
        }
        forward.removeAll()
    }

    func goBack(from current: SettingsNavigationIdentifier, navigationState: AppNavigationState) {
        guard let target = back.popLast() else { return }
        forward.append(current)
        travel(to: target, navigationState: navigationState)
    }

    func goForward(from current: SettingsNavigationIdentifier, navigationState: AppNavigationState) {
        guard let target = forward.popLast() else { return }
        back.append(current)
        travel(to: target, navigationState: navigationState)
    }

    private func travel(to pane: SettingsNavigationIdentifier, navigationState: AppNavigationState) {
        arriving = pane
        SettingsSearchNavigation.selectSidebarPane(pane, navigationState: navigationState)
    }
}
