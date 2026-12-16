//
//  AppState+Restart.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension AppState {
    /// Synchronous teardown on a clean quit: stops publishing and clears Control Center state first so
    /// nothing puts the snapshot back before the process exits.
    func prepareForTermination() {
        UpdateCenter.shared.stop()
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
        menuBarManager.revealGate.markTerminating()
        await finishTransientVisibility()
        _ = await restoreBlockedItems()
        controlStatePublisher.handleTermination()
        notchSuite.prepareForTermination()
        moduleHost.stopAll()
        menuBarManager.tearDownControlItemsForTermination()
    }
}

/// Owns a single relaunch attempt until the replacement opens or the request fails.
@MainActor
final class AppRelaunch {
    private var isRestarting = false

    /// exit(0) bypasses termination teardown; run it here to prevent macOS 27 ghost icons with dead menus after relaunch.
    func restart(_ state: AppState) {
        guard !isRestarting else { return }
        isRestarting = true

        // Save image cache to disk before restarting so new instance can load it
        state.imageCache.saveToDiskAndWait()

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = true
        config.promptsUserIfNeeded = false
        config.arguments = SingleInstanceRule.relaunchArguments(replacing: ProcessInfo.processInfo.processIdentifier)

        Task { @MainActor in
            // The replacement waits only ten seconds for our instance lock. Finish ejecting first.
            await UpdateCenter.shared.stop()?.value
            guard LiveApp.delegate?.termination.isPreparing != true else { return }
            do {
                _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
                await state.prepareForRestartExit()
                state.diagLog.info("Restart: tore down control items, waiting for MenuBarAgent to reclaim")
                try? await Task.sleep(for: .milliseconds(650))
                exit(0)
            } catch {
                guard LiveApp.delegate?.termination.isPreparing != true else { return }
                if SingleInstanceGuard.holdsInstanceLock { UpdateCenter.shared.start() }
                // Report asynchronous relaunch failures here so every triggering control gets visible feedback.
                state.diagLog.error("Failed to relaunch app: \(DiagnosticLogger.errorCode(error))")
                isRestarting = false
                let alert = NSAlert()
                alert.messageText = String(localized: "Couldn’t relaunch \(Constants.displayName)")
                alert.informativeText = String(
                    localized: "\(Constants.displayName) could not open a second copy of itself, so it stayed open and nothing changed. Quit and open it again to finish."
                )
                alert.runModal()
            }
        }
    }
}
