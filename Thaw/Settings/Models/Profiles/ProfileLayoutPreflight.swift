//
//  ProfileLayoutPreflight.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Checks access without prompting, taking the writer permit, or changing the saved arrangement.
@MainActor
enum ProfileLayoutPreflight {
    static func refusal(in appState: AppState, mechanism: MenuBarMechanism = .shared) -> ProfileApplyResult.Refusal? {
        guard appState.menuBarManager.sectionController.isOperational else { return .controllerUnavailable }
        // Before the backup and the writer permit (#474).
        if let hold = appState.menuBarManager.layoutHold { return .layoutUnreadable(newer: hold.newerVersion) }
        guard appState.itemManager.barReadability != .untrusted else { return .accessibilityUnavailable }
        guard mechanism.standDownReason == nil else { return .stoodDown }
        guard mechanism.canWriteTable, mechanism.mode != .perApp || mechanism.grantState(.tracked).isUsableForWrites else {
            return .missingGrant
        }
        guard mechanism.control.journal.peek() != nil else {
            return .journalUnreadable
        }
        return nil
    }
}
