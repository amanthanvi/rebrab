//
//  MaintenanceTools+PermissionResetNotice.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel

/// Durable notice persisted before Reset Permissions revokes grants while Per-app hides remain,
/// shown at the next launch until dismissed so an immediate quit or partial TCC failure never drops it.
nonisolated struct PendingPermissionResetNotice: Codable, Equatable, Sendable {
    /// Display names corresponding 1-to-1 with `hiddenBundleIDs` when `hiddenBundleIDs` is present;
    /// for decoded legacy payloads with `hiddenBundleIDs == nil`, these are name-only rows.
    var hiddenAppNames: [String]
    var unreadableJournal: Bool
    var hiddenBundleIDs: [String]?
    /// Name-only legacy rows preserved alongside keyed entries after later retries merge keyed apps.
    var legacyHiddenAppNames: [String]?
    /// Names of previously noted apps whose hides were verified restored on a later retry;
    /// the notice stays persisted until explicitly dismissed even once every known app is restored.
    var verifiedRestoredAppNames: [String]?

    init(
        hiddenAppNames: [String],
        unreadableJournal: Bool,
        hiddenBundleIDs: [String]? = nil,
        legacyHiddenAppNames: [String]? = nil,
        verifiedRestoredAppNames: [String]? = nil
    ) {
        self.hiddenAppNames = hiddenAppNames
        self.unreadableJournal = unreadableJournal
        self.hiddenBundleIDs = hiddenBundleIDs
        self.legacyHiddenAppNames = legacyHiddenAppNames
        self.verifiedRestoredAppNames = verifiedRestoredAppNames
    }

    /// Bundle-ID-keyed entries (`(bundleID, displayName)`). Empty for a pure legacy notice (`hiddenBundleIDs == nil`).
    var keyedEntries: [(bundleID: String, displayName: String)] {
        guard let ids = hiddenBundleIDs, ids.count == hiddenAppNames.count else { return [] }
        return zip(ids, hiddenAppNames).map { (bundleID: $0.0, displayName: $0.1) }
    }

    /// Name-only legacy rows with no recorded bundle ID.
    var nameOnlyEntries: [String] {
        if let ids = hiddenBundleIDs, ids.count == hiddenAppNames.count {
            return legacyHiddenAppNames ?? []
        }
        return hiddenAppNames + (legacyHiddenAppNames ?? [])
    }

    /// Every app name still unverified/hidden (keyed entries followed by any legacy name-only rows).
    var allRemainingHiddenAppNames: [String] {
        if let ids = hiddenBundleIDs, ids.count == hiddenAppNames.count {
            return hiddenAppNames + (legacyHiddenAppNames ?? [])
        }
        return nameOnlyEntries
    }
}

extension MaintenanceTools {
    /// Builds a durable notice when Reset Permissions revokes grants without restoring Per-app hides.
    @MainActor
    static func pendingPermissionResetNotice(
        for perAppResult: PerAppPermissionResetResult,
        displayNameForBundleID: (String) -> String
    ) -> PendingPermissionResetNotice? {
        switch perAppResult {
        case let .deferredWithoutGrant(bundleIDs) where !bundleIDs.isEmpty:
            return PendingPermissionResetNotice(
                hiddenAppNames: bundleIDs.map(displayNameForBundleID),
                unreadableJournal: false,
                hiddenBundleIDs: bundleIDs
            )
        case .deferredUnreadableJournal:
            return PendingPermissionResetNotice(hiddenAppNames: [], unreadableJournal: true)
        case .nothingToRestore, .restored, .deferredWithoutGrant, .blockedByCoexistence,
             .blockedByUnreadableJournal, .restoreFailed, .verificationFailed:
            return nil
        }
    }

    /// Reconciles any previously persisted notice with a new Reset Permissions attempt.
    ///
    /// Persisted entries are keyed by bundle ID, never merged or pruned by display name, and never
    /// cleared without the person's explicit dismissal:
    /// - An unreadable-journal retry keeps all prior entries and marks `unreadableJournal = true`.
    /// - A deferred-without-grant retry merges by bundle ID, keeping prior keyed rows, legacy name-only
    ///   rows, and any prior `unreadableJournal` flag.
    /// - `.nothingToRestore` leaves any prior notice untouched.
    /// - `.restored(bundleIDs:)` removes only keyed entries whose bundle ID was verified restored; legacy
    ///   name-only rows and `unreadableJournal` remain intact, and even when every previously noted app
    ///   has been verified restored, the notice stays persisted (noting they were restored) until dismissed.
    @MainActor
    static func reconciledPendingPermissionResetNotice(
        prior: PendingPermissionResetNotice?,
        perAppResult: PerAppPermissionResetResult,
        displayNameForBundleID: (String) -> String
    ) -> PendingPermissionResetNotice? {
        switch perAppResult {
        case .deferredUnreadableJournal:
            return PendingPermissionResetNotice(
                hiddenAppNames: prior?.hiddenAppNames ?? [],
                unreadableJournal: true,
                hiddenBundleIDs: prior?.hiddenBundleIDs,
                legacyHiddenAppNames: prior?.legacyHiddenAppNames,
                verifiedRestoredAppNames: prior?.verifiedRestoredAppNames
            )
        case let .deferredWithoutGrant(bundleIDs):
            return mergedDeferredNotice(
                prior: prior,
                newBundleIDs: bundleIDs,
                displayNameForBundleID: displayNameForBundleID
            )
        case let .restored(bundleIDs, _):
            return prunedRestoredNotice(
                prior: prior,
                restoredBundleIDs: bundleIDs
            )
        case .nothingToRestore, .blockedByCoexistence, .blockedByUnreadableJournal,
             .restoreFailed, .verificationFailed:
            return prior
        }
    }

    @MainActor
    private static func mergedDeferredNotice(
        prior: PendingPermissionResetNotice?,
        newBundleIDs: [String],
        displayNameForBundleID: (String) -> String
    ) -> PendingPermissionResetNotice? {
        guard !newBundleIDs.isEmpty else { return prior }
        var keyed = prior?.keyedEntries ?? []
        let legacy = prior?.nameOnlyEntries ?? []
        for bundleID in newBundleIDs where !keyed.contains(where: { $0.bundleID == bundleID }) {
            keyed.append((bundleID: bundleID, displayName: displayNameForBundleID(bundleID)))
        }
        return PendingPermissionResetNotice(
            hiddenAppNames: keyed.map(\.displayName),
            unreadableJournal: prior?.unreadableJournal ?? false,
            hiddenBundleIDs: keyed.map(\.bundleID),
            legacyHiddenAppNames: legacy.isEmpty ? nil : legacy,
            verifiedRestoredAppNames: prior?.verifiedRestoredAppNames
        )
    }

    @MainActor
    private static func prunedRestoredNotice(
        prior: PendingPermissionResetNotice?,
        restoredBundleIDs: [String]
    ) -> PendingPermissionResetNotice? {
        guard let prior else { return nil }
        let restoredIDs = Set(restoredBundleIDs)
        let priorKeyed = prior.keyedEntries
        let legacy = prior.nameOnlyEntries
        var keptKeyed = [(bundleID: String, displayName: String)]()
        var restoredNames = prior.verifiedRestoredAppNames ?? []
        for entry in priorKeyed {
            if restoredIDs.contains(entry.bundleID) {
                if !restoredNames.contains(entry.displayName) {
                    restoredNames.append(entry.displayName)
                }
            } else {
                keptKeyed.append(entry)
            }
        }
        // Keep the persisted notice even if every keyed app is now verified restored; clearing always
        // requires the person's explicit dismissal of the launch notice.
        return PendingPermissionResetNotice(
            hiddenAppNames: keptKeyed.map(\.displayName),
            unreadableJournal: prior.unreadableJournal,
            hiddenBundleIDs: keptKeyed.map(\.bundleID),
            legacyHiddenAppNames: legacy.isEmpty ? nil : legacy,
            verifiedRestoredAppNames: restoredNames.isEmpty ? nil : restoredNames
        )
    }

    /// Reads any pending Reset Permissions hidden-app notice from defaults.
    nonisolated static func loadPendingPermissionResetNotice(
        from defaults: UserDefaults = Defaults.store
    ) -> PendingPermissionResetNotice? {
        guard let data = defaults.data(forKey: Defaults.Key.pendingPermissionResetNotice.rawValue) else {
            return nil
        }
        return try? JSONDecoder().decode(PendingPermissionResetNotice.self, from: data)
    }

    /// Persists or clears the pending Reset Permissions hidden-app notice in defaults.
    nonisolated static func savePendingPermissionResetNotice(
        _ notice: PendingPermissionResetNotice?,
        to defaults: UserDefaults = Defaults.store
    ) {
        let key = Defaults.Key.pendingPermissionResetNotice.rawValue
        guard let notice, let data = try? JSONEncoder().encode(notice) else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(data, forKey: key)
    }

    /// Count-only diagnostic log line (no app names or bundle IDs, per W-LOGS).
    /// User-facing explanation naming the remaining hidden apps and how to show them again.
    nonisolated static func deferredNoticeText(for notice: PendingPermissionResetNotice) -> String {
        let remaining = notice.allRemainingHiddenAppNames
        if notice.unreadableJournal, !remaining.isEmpty {
            let names = remaining.joined(separator: ", ")
            return String(
                localized: "Control Center access was missing and the record of hidden apps couldn't be read, so these apps may still be hidden: \(names). Use Restore Missing Items on next launch or turn them back on in System Settings \(Constants.menuArrow) Menu Bar."
            )
        }
        if notice.unreadableJournal {
            return String(
                localized: "Control Center access was missing and the record of hidden apps couldn't be read. Use Restore Missing Items on next launch or turn hidden apps back on in System Settings \(Constants.menuArrow) Menu Bar."
            )
        }
        if !remaining.isEmpty {
            let names = remaining.joined(separator: ", ")
            return String(
                localized: "Control Center access was already missing, so these apps remain hidden: \(names). Pick Control Center's app list on next launch and use Restore Missing Items, or turn them back on in System Settings \(Constants.menuArrow) Menu Bar."
            )
        }
        let restored = notice.verifiedRestoredAppNames ?? []
        if !restored.isEmpty {
            let names = restored.joined(separator: ", ")
            return String(
                localized: "A later permission reset verified that these previously noted apps were switched back on: \(names). Dismiss this notice once you've checked your menu bar."
            )
        }
        return String(
            localized: "A later permission reset verified that the previously noted apps were switched back on. Dismiss this notice once you've checked your menu bar."
        )
    }

    @MainActor
    static func makePendingPermissionResetAlert(for notice: PendingPermissionResetNotice) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if notice.allRemainingHiddenAppNames.isEmpty, !notice.unreadableJournal {
            alert.messageText = String(localized: "Previously Hidden Apps Restored")
        } else {
            alert.messageText = String(localized: "Apps Still Hidden After Permission Reset")
        }
        alert.informativeText = deferredNoticeText(for: notice)
        alert.addButton(withTitle: String(localized: "OK"))
        return alert
    }

    /// Default modal runner for the persisted launch notice.
    @MainActor
    static func runPendingPermissionResetAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }

    /// Shows the persisted still-hidden notice at launch and clears it only after explicit acknowledgment.
    @MainActor
    @discardableResult
    static func showPendingPermissionResetNoticeIfNeeded(
        defaults: UserDefaults = Defaults.store,
        run: @MainActor (NSAlert) -> NSApplication.ModalResponse = runPendingPermissionResetAlert
    ) -> Bool {
        guard let notice = loadPendingPermissionResetNotice(from: defaults) else {
            return false
        }
        let response = run(makePendingPermissionResetAlert(for: notice))
        if response == .alertFirstButtonReturn {
            savePendingPermissionResetNotice(nil, to: defaults)
        }
        return true
    }
}
