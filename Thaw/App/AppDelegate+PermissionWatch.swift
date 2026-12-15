//
//  AppDelegate+PermissionWatch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import ThawAXCore

extension AppDelegate {
    /// Configures per-element and process-wide AX messaging timeouts once at launch so
    /// synchronous IPC and `AXUIElementCopyElementAtPosition` stay bounded without per-call mutation.
    static func configureAXMessagingTimeouts() {
        // Override per-element default with defaults write com.amanthanvi.rebrab axMessagingTimeout -float <seconds>.
        AXElement.defaultMessagingTimeout = Float(
            max(0, (Defaults.object(forKey: .axMessagingTimeout) as? Double) ?? 0)
        )
        // Set the system-wide AX messaging timeout once at launch (0.25 s, as main used; R1).
        AXPrimitives.configureSystemWideMessagingTimeout(AXPrimitives.defaultMessagingTimeout)
    }

    func configureAXMessagingTimeouts() {
        Self.configureAXMessagingTimeouts()
    }

    /// What every launch path needs before it branches: the conflicting-app warning, any persisted
    /// Reset Permissions notice, the sweep of the Settings link's leftover import handoff directories (#428),
    /// and the permission watch (ONB-016), which starts before the testing launch and onboarding so a grant
    /// changed during either is heard.
    func prepareLaunchPaths(
        showConflictingAppWarning: @MainActor () -> Void = { ConflictingAppDetector.showWarningIfNeeded() },
        pendingResetNoticeDefaults: UserDefaults = Defaults.store,
        runPendingResetNoticeAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse = MaintenanceTools.runPendingPermissionResetAlert,
        sweepHandoffs: @MainActor () -> Void = SettingsLinkHandoffs.sweepAtLaunch,
        startPermissionWatch: (@MainActor () -> Void)? = nil
    ) {
        showConflictingAppWarning()
        sweepHandoffs()
        MaintenanceTools.showPendingPermissionResetNoticeIfNeeded(
            defaults: pendingResetNoticeDefaults,
            run: runPendingResetNoticeAlert
        )
        if let startPermissionWatch {
            startPermissionWatch()
        } else {
            appState.startPermissionWatch()
        }
    }
}
