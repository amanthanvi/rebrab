//
//  AppState+Modules.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension AppState {
    /// Wires and starts the authenticated local module event socket and arms the initial Scripts
    /// backlog enable state before `profileManager.performSetup` so startup switches never race
    /// ahead of the server.
    func startModuleEventChannel() {
        ProfileSwitchAnnouncer.triggerMenuBar = menuBarManager
        ProfileSwitchAnnouncer.configureHost(moduleHost: moduleHost) { [weak self] in
            guard let manager = self?.profileManager, let activeID = manager.activeProfileID else {
                return ProfileSwitchAnnouncer.ActiveProfileSnapshot(id: nil, name: nil)
            }
            let name = manager.profiles.first(where: { $0.id == activeID })?.name
            return ProfileSwitchAnnouncer.ActiveProfileSnapshot(id: activeID, name: name)
        }
        ProfileSwitchAnnouncer.triggersGone = { [weak self] in
            self?.profileManager.applyCoordinator.discardTriggerRetriesSilently()
            self?.profileManager.applyCoordinator.endCondition(.trigger)
        }
        moduleHost.startEventServer()
    }

    /// Starts module termination observation, Space reporting, and enabled bundled modules.
    func startModules() {
        moduleHost.startObservingTerminations(spaceChanges: spaceChanges)
        Task { await moduleHost.startAll() }
    }
}
