//
//  AppState+Restart.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

extension AppState {
    /// Synchronous teardown on a clean quit: stops publishing and clears Control Center state first so
    /// nothing puts the snapshot back before the process exits.
    func prepareForTermination() {
        controlStatePublisher.handleTermination()
        menuBarManager.nativeAppHidingExperiment.prepareForTermination()
        menuBarManager.systemExtraTakeover.prepareForTermination()
        moduleHost.stopAll()
        notchSuite.prepareForTermination()
    }

    /// What a restart does before this copy exits, as a clean quit would. Blocked items are put back so
    /// none stays off-screen (a no-op on macOS 27), and safe mode sees a clean quit, not a crash. Every
    /// module is stopped while this copy still runs: each ends with the copy that launched it, so one left
    /// running would quit as this copy exits, count as a crash, or race the new copy starting it again.
    /// The control items go last.
    func prepareForRestartExit() async {
        await prepareForRestartExit(restoreBlockedItems: { await itemManager.restoreBlockedItemsToVisible() })
    }

    func prepareForRestartExit(restoreBlockedItems: @MainActor () async -> Int) async {
        moduleHost.beginHostQuitAnnouncement()
        _ = await restoreBlockedItems()
        controlStatePublisher.handleTermination()
        notchSuite.prepareForTermination()
        moduleHost.stopAll()
        menuBarManager.tearDownControlItemsForTermination()
    }
}
