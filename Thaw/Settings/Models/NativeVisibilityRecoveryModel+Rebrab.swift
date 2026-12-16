//
//  NativeVisibilityRecoveryModel+Rebrab.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarControl
import MenuBarControlCore

// MARK: - Rebrab's recovery over Control Center's app list

extension NativeVisibilityRecoveryModel {
    /// What recovery reads: every app switched off in System Settings › Menu Bar, and those of them Rebrab's
    /// own record (Per-app hiding's journal) says it switched off, with when (MB-SEC-024). Only Rebrab's valid
    /// hides count (MenuBarAllowState.rebrabHides).
    nonisolated static func inventory(tracked: TrackedApplications, journal: Journal) -> Inventory {
        var hides = MenuBarAllowState.rebrabHides(in: journal)
        let reading = MenuBarAllowState.reading(of: tracked, switchedOffByRebrab: Set(hides.keys))
        var off = Set(reading.allowed.filter { !$0.value }.keys)
        for (item, entry) in journal.appleHides {
            let identifier = AppleMenuItems.recoveryID(item)
            hides[identifier] = entry.at
            off.insert(identifier)
        }
        return Inventory(disabled: off.sorted(), recorded: hides.filter { off.contains($0.key) })
    }

    /// What a restore of the selected apps did, from the mechanism's report: an app is on when it was switched
    /// back on or already was; any other selected app is skipped, with why.
    nonisolated static func result(selected: Set<String>, outcome: AppAllowanceStore.RestoreOutcome?) -> RestoreResult {
        var restored = result(
            selected: selected,
            switchedOn: (outcome?.replayed.map(\.key) ?? []) + (outcome?.alreadyRestored ?? []),
            skipped: (outcome?.skipped ?? []).map { ($0.key, $0.reason) }
        )
        restored.noCopyKept = outcome?.noCopyKept ?? false
        return restored
    }

    /// The same from the mechanism's lists: the apps it switched back on or found on, and those it skipped.
    nonisolated static func result(selected: Set<String>, switchedOn: [String], skipped skips: [(String, String)]) -> RestoreResult {
        let turnedOn = Set(switchedOn).intersection(selected)
        var skipped: [String: String] = [:]
        for (bundleID, reason) in skips where selected.contains(bundleID) && !turnedOn.contains(bundleID) {
            skipped[bundleID] = reason
        }
        for bundleID in selected where !turnedOn.contains(bundleID) && skipped[bundleID] == nil {
            skipped[bundleID] = String(localized: "\(Constants.displayName)’s record no longer lists it")
        }
        return RestoreResult(turnedOn: turnedOn.sorted(), skipped: skipped)
    }

    /// Whether recovery reads Control Center's list: with a grant it does; without one it asks only while
    /// Rebrab's record holds hides (MenuBarAllowState.rebrabHides), since only those are Rebrab's to switch back
    /// on (ONB-005). A Present's reveal or an entry that started off is never switched on here.
    static func access(hasGrant: Bool, hasHides: Bool, ask: () -> Bool) -> Access {
        if hasGrant { return .granted }
        guard hasHides else { return .notNeeded }
        return ask() ? .granted : .refused
    }

    /// Rebrab's environment. Access to Control Center's list is asked for only while Rebrab's record holds
    /// hides (ONB-005). A restore replays only the selected apps of Rebrab's own record, only from off to on,
    /// through the mechanism's lock, so apps the user switched off stay off. The lock keeps a copy of the list
    /// first (ControlCenterListBackups); when it can't keep one, the apps are still switched on, and the result
    /// says no copy was kept (noCopyKept). An unreadable record is set aside by acknowledging the quarantine.
    static func rebrabEnvironment(
        mechanism: MenuBarMechanism = .shared,
        isRequested: @escaping () -> Bool = { MainActor.assumeIsolated { NativeVisibilityRecoveryLaunch.isRequested } },
        conflictingApplications: @escaping () -> [String] = {
            MainActor.assumeIsolated { NativeVisibilityRecoveryLaunch.conflictingApplications() }
        },
        disableNativeHiding: @escaping () -> Void = { Defaults.set(false, forKey: .enableNativeAppHiding) }
    ) -> Environment {
        let control = mechanism.control
        let ensureExclusiveAccess = {
            try NativeVisibilityRecoveryLaunch.ensureExclusiveAccess(isRequested: isRequested(), conflictingApplications: conflictingApplications())
        }
        return Environment(
            conflictingApplications: conflictingApplications,
            disableNativeHiding: disableNativeHiding,
            requestAccess: {
                // An unreadable record throws here, before anything is asked.
                let journal = try control.journal.load()
                let hasHides = !journal.appleHides.isEmpty || !MenuBarAllowState.rebrabHides(in: journal).isEmpty
                return access(hasGrant: mechanism.grantState(.tracked).isUsableForWrites, hasHides: hasHides) {
                    mechanism.requestGrant(.tracked)
                }
            },
            inspect: {
                try ensureExclusiveAccess()
                let journal = try control.journal.load()
                let tracked = try mechanism.withAccess(.tracked) { try control.allowance.read() }
                return inventory(tracked: tracked, journal: journal)
            },
            restore: { selected in
                try ensureExclusiveAccess()
                // An unreadable record throws its own error here, so the screen explains it.
                _ = try control.journal.load()
                let report = await mechanism.restorePerAppHides(only: selected)
                MenuBarAllowState.invalidate()
                guard report.failures.isEmpty else { throw RestoreFailed(details: report.failures) }
                let apple = report.restoredAppleItems.map(AppleMenuItems.recoveryID)
                var restored = result(selected: selected.subtracting(apple), outcome: report.tracked)
                restored.turnedOn = (restored.turnedOn + apple).sorted()
                return restored
            },
            displayName: { bundleID in
                if let item = AppleMenuItems.recoverySwitch(bundleID) { return AppleMenuItems.name(item) }
                return NativeVisibilityRecoveryLaunch.displayName(
                    forBundleID: bundleID,
                    applicationURL: NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                )
            },
            isUnreadableRecord: NativeVisibilityRecoveryLaunch.isUnreadableRecord,
            setAsideUnreadableRecords: {
                try ensureExclusiveAccess()
                let acknowledged = try control.journal.acknowledgeQuarantine()
                mechanism.noteJournalChanged()
                // A record from a newer build isn't damaged: it stays, and this build leaves it alone.
                do { _ = try control.journal.load() } catch JournalError.newerVersion { throw RecoveryError.newerRecord }
                return acknowledged
            },
            bypassRecovery: nil
        )
    }

    struct RestoreFailed: LocalizedError {
        var details: [String]

        var errorDescription: String? {
            String(localized: "Some apps couldn’t be turned back on: \(details.joined(separator: "; ")). Rebrab’s record of them is kept, so you can try again.")
        }
    }
}
