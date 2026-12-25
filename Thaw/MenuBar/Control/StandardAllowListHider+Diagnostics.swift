//
//  StandardAllowListHider+Diagnostics.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// What each assertion allowed and why an app was left off, for the log (#76's live check: items of apps Rebrab
/// didn't hide left the bar when one fixture moved to Hidden). Public logs report counts only, never bundle IDs or titles.
extension StandardAllowListHider {
    /// The last allowance installed and what it was made from; nil while no assertion is up.
    struct AllowanceRecord: Equatable {
        var apps: Set<String>
        var hidden: Set<String>
        /// Running apps that can show menu bar items (not background-only), without those in `hidden` or `alwaysAllowed`.
        var running: Set<String>
        /// Every running app.
        var allRunning: Set<String>
        var alwaysAllowed: Set<String>

        /// Whether bundleID is allowed, and why not when it isn't.
        func status(of bundleID: String) -> String {
            if apps.contains(bundleID) { return "allowed" }
            if hidden.contains(bundleID) { return "not allowed: hidden" }
            if !allRunning.contains(bundleID) { return "not allowed: not running under this bundle identifier" }
            if !running.contains(bundleID), !alwaysAllowed.contains(bundleID) { return "not allowed: background-only and not known to Rebrab" }
            return "not allowed: no rule says why"
        }
    }

    static var lastAllowance: AllowanceRecord?

    static func logAllowance(_ record: AllowanceRecord, systemItems systemItemCount: Int) {
        let fixtures = TestingWriteScope.runningAppsInScope()
        let allowedFixtureCount = fixtures.count { record.apps.contains($0) }
        let hiddenFixtureCount = fixtures.count { record.hidden.contains($0) }
        diagLog.debug("assertion: allowing \(record.apps.count) app(s) and \(systemItemCount) Apple item(s); hiding \(record.hidden.count) app(s); fixtures=\(fixtures.count) allowed=\(allowedFixtureCount) hidden=\(hiddenFixtureCount)")
    }

    /// For the owners whose items left the bar since the last scan: counts by assertion state.
    static func logItemsLeft(owners: Set<String>) {
        guard !owners.isEmpty else { return }
        let allowedCount = owners.count { lastAllowance?.apps.contains($0) == true }
        let hiddenCount = owners.count { lastAllowance?.hidden.contains($0) == true }
        let hasAssertion = lastAllowance != nil
        diagLog.debug("items left the bar since the last scan: owners=\(owners.count) allowed=\(allowedCount) hidden=\(hiddenCount) assertionUp=\(hasAssertion)")
    }
}
