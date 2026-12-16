//
//  ProfileApplyNotice.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension ProfileApplyResult {
    /// The attempt's own notice, suitable for Profiles, a HUD or an unattended result.
    var notice: String? {
        var messages: [String] = []
        if let explanation = layoutExplanation {
            if settings.wereApplied {
                messages.append(String(localized: "The profile's settings were applied."))
            }
            messages.append(explanation)
            switch recovery {
            case .none: break
            case .skipped:
                messages.append(String(localized: "Rebrab couldn't safely restore the previous arrangement automatically."))
            case .restored:
                messages.append(String(localized: "Rebrab restored the previous menu bar arrangement."))
            case .incomplete:
                messages.append(String(localized: "Rebrab tried to restore the previous arrangement but couldn't verify all of it."))
            }
            if backupURL != nil {
                messages.append(String(localized: "The previous arrangement is available in Repair."))
            }
        }
        if case let .applied(notchWarnings) = settings {
            messages.append(contentsOf: notchWarnings)
        }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    private var layoutExplanation: String? {
        switch layout {
        case .notRequested, .applied:
            nil
        case .refused(.invalidSettings):
            ProfileImportPolicy.ImportError.invalidSettings.errorDescription
        case .refused(.barUnreadableBeforeBackup) where retryPending:
            String(localized: "Rebrab couldn't save a backup of the current arrangement, so it didn't apply the profile. It will try again when the menu bar is showing.")
        case .refused(.backupUnavailable), .refused(.barUnreadableBeforeBackup):
            String(localized: "Rebrab couldn't save a backup of the current arrangement, so it didn't apply the profile. Try again when the menu bar is showing.")
        case .refused(.accessibilityUnavailable):
            String(localized: "Rebrab needs Accessibility access to apply the arrangement. Turn it on in System Settings and try again.")
        case .refused(.missingGrant):
            String(localized: "Rebrab needs permission to manage the menu bar arrangement. Check Layout in Settings and try again.")
        case .refused(.controllerUnavailable), .refused(.stoodDown), .refused(.journalUnreadable):
            String(localized: "Rebrab couldn't start the arrangement. Check Layout or Repair in Settings and try again.")
        // An automatic apply says nothing: Layout already says why (#474). One the person asked for says it once.
        case let .refused(.layoutUnreadable(newer)):
            if case .automatic = origin { nil } else { HeldLayoutText.profileNotApplied(newer: newer) }
        case .refused(.layoutRefused), .failed:
            String(localized: "Rebrab couldn't apply the requested menu bar arrangement. You can apply the profile again.")
        case .refused(.barUnreadableInLane) where retryPending:
            String(localized: "Rebrab couldn't read the menu bar, so it didn't change the arrangement. It will try again when the menu bar is showing.")
        case .refused(.barUnreadableInLane):
            String(localized: "Rebrab couldn't read the menu bar, so it didn't change the arrangement. Try again when the menu bar is showing.")
        case .unverified:
            String(localized: "Rebrab couldn't verify the menu bar arrangement. You can apply the profile again when the menu bar is showing.")
        case .interrupted:
            String(localized: "The profile apply was interrupted. You can apply the profile again.")
        case .superseded:
            String(localized: "A newer request took over before the profile finished applying.")
        }
    }
}

nonisolated struct ProfileApplyReportedError: LocalizedError {
    let explanation: String

    var errorDescription: String? { explanation }
}
