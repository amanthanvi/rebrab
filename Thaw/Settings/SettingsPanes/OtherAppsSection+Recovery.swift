//
//  OtherAppsSection+Recovery.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What the pane offers for a Remove it couldn't confirm, once the app's list no longer has that row (r3 §3).
extension OtherAppsSection {
    /// A Remove left unconfirmed whose row the app no longer lists, by its exact bytes.
    static func isMissingRemoval(_ edit: PrivacyApprovalsCoordinator.Unconfirmed, settings: PrivacySettings) -> Bool {
        edit.isRemoval && !settings.hasApproval(Data(edit.bundleID.utf8))
    }

    /// "Remove again" for a missing row the literal check accepts; the app decides at commit whether anything
    /// registered under it still needs withdrawing.
    static func offersRemoveAgain(_ edit: PrivacyApprovalsCoordinator.Unconfirmed, settings: PrivacySettings) -> Bool {
        isMissingRemoval(edit, settings: settings) && ApprovalsSettingsLink.acceptsLiteralRemoval(edit.bundleID)
    }

    /// A missing malformed or oversized row: no retry, only the line that says Off or the app's quit releases it.
    static func needsOffOrQuit(_ edit: PrivacyApprovalsCoordinator.Unconfirmed, settings: PrivacySettings) -> Bool {
        isMissingRemoval(edit, settings: settings) && !ApprovalsSettingsLink.acceptsLiteralRemoval(edit.bundleID)
    }
}
