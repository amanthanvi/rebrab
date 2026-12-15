//
//  AppDelegate+Quit.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation

extension AppDelegate {
    struct TerminationAttempt {
        var isPreparing = false
        var hasReplied = false
        var id = UUID()
        var timeoutTask: Task<Void, Never>?
        var reply: (NSApplication, Bool) -> Void = { $0.reply(toApplicationShouldTerminate: $1) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if NativeVisibilityRecoveryLaunch.isHandingOff {
            // Do not release reveal holds or run layout reconciliation during recovery handoff; queued presses still stop.
            appState.menuBarManager.revealGate.markTerminating()
            appState.menuBarManager.tearDownControlItemsForTermination()
            return .terminateNow
        }
        guard !termination.isPreparing else { return .terminateLater }
        // Before anything else, so the modules hear it well before they are stopped, and no approval dialog holds the quit.
        announceQuit()

        let attemptID = UUID()
        let reply = termination.reply
        termination.id = attemptID
        termination.timeoutTask?.cancel()
        termination.isPreparing = true
        termination.hasReplied = false
        appState.diagLog.info("Application asked to terminate \(QuitRequestSource.current()) - restoring blocked items asynchronously")

        Task { @MainActor in
            _ = await appState.itemManager.restoreBlockedItemsToVisible()
            guard termination.id == attemptID else { return }
            // macOS 27 can leave dead status icons on exit; remove them explicitly and let MenuBarAgent reclaim them before quitting.
            appState.menuBarManager.tearDownControlItemsForTermination()
            try? await Task.sleep(for: .milliseconds(150))
            guard termination.id == attemptID else {
                return
            }
            termination.timeoutTask?.cancel()
            replyToTerminationRequest(sender, timedOut: false, reply: reply)
        }

        termination.timeoutTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            guard termination.id == attemptID else {
                return
            }
            replyToTerminationRequest(sender, timedOut: true, reply: reply)
        }

        return .terminateLater
    }

    func applicationWillTerminate(_: Notification) {
        appState.menuBarManager.revealGate.markTerminating()
        appState.diagLog.info("Application will terminate")
        appState.prepareForTermination()
    }

    private func replyToTerminationRequest(
        _ sender: NSApplication,
        timedOut: Bool,
        reply: (NSApplication, Bool) -> Void
    ) {
        guard !termination.hasReplied else {
            return
        }

        termination.hasReplied = true
        termination.isPreparing = false
        termination.timeoutTask?.cancel()
        termination.timeoutTask = nil

        if timedOut {
            appState.diagLog.warning("Blocked item restore operation timed out during app termination")
        } else {
            appState.diagLog.info("Blocked item restore operation completed during app termination")
        }

        reply(sender, true)
    }

    /// What the app does first when it is asked to quit: queued presses are stopped, the module host enters
    /// quitting drain before modules are told (so exits never count as crashes or relaunch), and any approval
    /// dialog is closed as a decline, so the quit isn't held until someone answers it (#128).
    func announceQuit() {
        appState.menuBarManager.revealGate.markTerminating()
        appState.moduleHost.beginHostQuitAnnouncement()
        SettingsURIApprovalAlert.cancelForQuit()
    }
}
