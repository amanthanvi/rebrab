//
//  AppState+DisplayChanges.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

extension AppState {
    /// The menu bar watcher starts earlier, before the item manager is ready for profile switches.
    func makeDisplayChangeCoordinator(watcher: ActiveMenuBarDisplayWatcher) -> DisplayChangeCoordinator {
        let effects = MenuBarDisplayChangeEffects(
            itemManager: itemManager,
            repairs: itemManager.repairs,
            imageCache: imageCache,
            displaySettings: settings.displaySettings,
            profiles: profileManager,
            presentationMonitor: presentationMonitor,
            menuBarManager: menuBarManager
        )
        let coordinator = DisplayChangeCoordinator(environment: displayEnvironment, effects: effects)
        effects.displayProfileSwitch.watchOwners(
            using: watcher,
            on: profileManager,
            enabled: { [profilesFeature] in profilesFeature.isOn },
            settling: { [weak coordinator, displayEnvironment, gate = profileManager.launchGate] in
                coordinator?.isRunning != true || gate.isLaunching || displayEnvironment.isSettling
            },
            connected: { [weak profileManager] in profileManager?.connectedDisplaySet()?.identifiers },
            place: { [weak profileManager] in profileManager?.place() ?? (nil, nil) }
        )
        return coordinator
    }

    /// Always-show starts holding here, with the coordinator, so every hold it takes ends with a coordinator run.
    func startDisplayChangeCoordinator() {
        menuBarManager.alwaysShowHiddenItemsController?.holdDuringDisplayChanges(
            invalidations: displayEnvironment.invalidations,
            settlements: displayEnvironment.settlements
        )
        displayChangeCoordinator.start()
    }
}
