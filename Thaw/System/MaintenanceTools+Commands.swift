//
//  MaintenanceTools+Commands.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// What the maintenance tools run and how a failure reads, apart from running them.
nonisolated extension MaintenanceTools {
    nonisolated enum ToolError: LocalizedError, Equatable {
        case commandFailed(String, Int32, String)
        case maintenanceOperationInProgress
        case repairDrainTimedOut
        case perAppRestoreBlockedByCoexistence([String])
        case perAppRestoreBlockedByJournal(UnreadableJournalKind, String)
        case perAppRestoreFailed(String)
        case perAppRestoreVerificationFailed([String])
        case grantRevocationFailed(String)
        case tccResetFailed(String, deferredNotice: String? = nil)

        var errorDescription: String? {
            switch self {
            case let .commandFailed(command, status, detail):
                let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    return String(localized: "\(command) failed with exit status \(status).")
                }
                return String(localized: "\(command) failed with exit status \(status): \(trimmed)")
            case .maintenanceOperationInProgress:
                return String(localized: "Another menu bar maintenance operation is already in progress.")
            case .repairDrainTimedOut:
                return String(
                    localized: "A menu bar repair didn't finish in time. Wait a moment and try Reset Permissions again, or relaunch \(Constants.displayName) first."
                )
            case .perAppRestoreBlockedByCoexistence:
                return String(
                    localized: "Quit the other menu bar manager first so \(Constants.displayName) can switch hidden apps back on before resetting permissions."
                )
            case let .perAppRestoreBlockedByJournal(kind, _):
                switch kind {
                case .quarantined:
                    return String(
                        localized: "\(Constants.displayName)'s record of hidden apps was moved aside as unreadable. Review it in Layout or use Restore Missing Items before resetting permissions."
                    )
                case .corrupt:
                    return String(
                        localized: "\(Constants.displayName)'s record of hidden apps is damaged and couldn't be read. Review it in Layout or use Restore Missing Items before resetting permissions."
                    )
                case .newerVersion:
                    return String(
                        localized: "\(Constants.displayName)'s record of hidden apps was written by a newer build. Open that build or use Restore Missing Items before resetting permissions."
                    )
                case .unreadable:
                    return String(
                        localized: "\(Constants.displayName) couldn't read its record of hidden apps. Use Restore Missing Items before resetting permissions."
                    )
                }
            case let .perAppRestoreFailed(detail):
                return String(
                    localized: "\(Constants.displayName) couldn't switch hidden apps back on before resetting permissions: \(detail)"
                )
            case let .perAppRestoreVerificationFailed(unresolved):
                let list = unresolved.joined(separator: ", ")
                return String(
                    localized: "\(Constants.displayName) couldn't verify that all hidden apps were switched back on (\(list)). Permissions were not reset."
                )
            case let .grantRevocationFailed(detail):
                return String(localized: "Couldn't clear \(Constants.displayName)'s picked-file grants: \(detail)")
            case let .tccResetFailed(detail, deferredNotice):
                let base = String(
                    localized: "Couldn't finish resetting system permissions (\(detail)). \(Constants.displayName) stopped hiding and moving items until you retry Reset Permissions or relaunch."
                )
                if let deferredNotice, !deferredNotice.isEmpty {
                    return "\(base) \(deferredNotice)"
                }
                return base
            }
        }
    }

    /// The tccutil arguments that reset Thaw's Accessibility and Screen Recording decisions.
    static func permissionResetArguments(bundleID: String) -> [[String]] {
        [["reset", "Accessibility", bundleID], ["reset", "ScreenCapture", bundleID]]
    }

    /// The files the user picked in an open panel to give Thaw access: the
    /// menu bar layout table, Control Center's app list and the optional sync folder.
    static let pickedFileBookmarkKeys = [
        Defaults.Key.menuBarLayoutTableBookmark.rawValue,
        "NativeAppHidingAppListBookmark",
        "NativeVisibilityRecoveryFileBookmark",
        Defaults.Key.profileSync.rawValue,
    ]

    /// Forgets every picked-file grant, so each file has to be picked again.
    static func removePickedFileGrants(from defaults: UserDefaults) {
        for key in pickedFileBookmarkKeys {
            defaults.removeObject(forKey: key)
        }
    }
}
