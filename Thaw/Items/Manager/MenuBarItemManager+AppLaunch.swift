//
//  MenuBarItemManager+AppLaunch.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

extension MenuBarItemManager {
    /// Logs a launch and settles the bar when it is a relaunch of an app Thaw tracks an item for.
    func noteAppLaunched(bundleID: String?) {
        Self.diagLog.debug("App launched\(bundleID.map { " (\($0))" } ?? "")")
        let concealed = concealedLaunchBundleIDs()
        if let settle = Self.launchSettle(bundleID: bundleID, knownIdentifiers: knownItemIdentifiers, concealedBundleIDs: concealed) {
            barSettling.note(settle)
        } else if let bundleID, concealed.contains(bundleID) {
            Self.diagLog.debug("App launched (\(bundleID)) while Standard's assertion leaves it out: no settle")
        }
    }

    /// The settle a launch starts. A tracked app's item is about to re-register, and the move pass waits on
    /// barSettling.settled() until it re-pairs, or a bulk apply on the moving bar sweeps hidden items into Visible.
    ///
    /// None for an app Standard's active assertion leaves out (#231): its item registers with no extras menu bar, so
    /// the walk can't read it and it can't re-pair, and the wait would only hold move passes for its full 12 s. No walk
    /// lists it meanwhile, so no pass can place it; publication lists it from its retained snapshot as an ownerless copy
    /// (#262), which no move, settle sample or retained write reaches. When the assertion later allows the app, no
    /// settle starts: only the restriction change's holds (reorders for 10 s, the saved-order mirror until the bar is
    /// quiet) and the repair after a restriction change. It gets an extras bar at the first inline reveal of its
    /// section, which lists it, and keeps it after the rehide (#231's live look); until then only the ownerless copy
    /// stands for it.
    ///
    /// With no assertion up the set is empty, so a lone hidden app's relaunch still settles, on purpose: the same
    /// launch raises the assertion, and the settle holds move passes through the reflow that follows. It isn't
    /// counted on to re-pair the item, which can register only once the reapply has concealed it: the hider's
    /// activation is asynchronous, and r218b's concealed relaunch never got an extras bar. Extending the rule to this
    /// case waits for a live look at that reflow.
    static nonisolated func launchSettle(
        bundleID: String?,
        knownIdentifiers: Set<String>,
        concealedBundleIDs: Set<String>
    ) -> BarSettling.Disturbance? {
        guard let bundleID, !concealedBundleIDs.contains(bundleID), tracksMenuBarItem(bundleID: bundleID, in: knownIdentifiers)
        else { return nil }
        return .appLaunched(bundleID: bundleID)
    }
}
