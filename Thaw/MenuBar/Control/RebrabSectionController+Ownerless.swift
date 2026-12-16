//
//  RebrabSectionController+Ownerless.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// #231: the item of an app that relaunched while Standard's assertion leaves it out, listed from its retained snapshot.
///
/// Such an app registers its item with no Accessibility extras menu bar, so no walk can list it until the app is allowed.
/// Its retained snapshot names the process that quit, and publication keeps only items whose process runs
/// (`MenuBarItemCache.retainingRunningOwners`), so the item was missing from Search, the Rebrab Bar, the Always Hidden
/// panel, Layout and a trigger's item list. The ownerless snapshot is that snapshot with no process: publication keeps it
/// while its app runs, and a press resolves the one running process (`ItemOwnerLookup.resolving`) and presents the app,
/// as for any concealed item. It's made only where the snapshot is published, and never written to the retained store.
extension RebrabSectionController {
    /// What publication reads of the Mac for a retained snapshot. Tests replace it.
    struct OwnerlessInputs {
        /// The apps Standard's assertion leaves out: empty without an assertion, after a stop or a failed activation, and
        /// while a MenuBarAgent restart leaves it uncertain (#246).
        var concealed: @MainActor () -> Set<String> = { MenuBarMechanism.shared.standard.concealedBundleIDs }
        /// The running apps as the latest cache pass read them, off the main actor (`noteRunning`); nil before the first.
        /// Every snapshot is judged by it: in a pass, by the same read the liveness filter then uses, and outside one (a
        /// reset, the missing-item message, `layoutListing`), by the latest pass's. Never a read on the main actor. Outside a
        /// pass nothing filters by liveness, so `layoutListing` has a quit app's snapshot; every list the user reads (Layout,
        /// Search, the Rebrab Bar, the panel) lists only what publication published (#277, #282, `publishedListing`).
        var running: RunningApplicationSnapshot?
        /// IDs actually observed before retained snapshots joined this pass.
        var walkedAppleKeys: Set<String>?
        var publishedAppleKeys: Set<String> = []
    }

    /// Takes the running apps a cache pass read, before it rebuckets (`MenuBarItemCache.rebucketedLive`).
    func noteRunning(_ running: RunningApplicationSnapshot) {
        ownerlessInputs.running = running
    }

    /// A failed handoff or a switch Standard cannot cover may outlive the Per-app
    /// plan. Its exact retained tile is the way back to Visible, even if its helper quit.
    var withdrawnAppleIdentifiers: Set<String> {
        guard !TestingWriteScope.isRestricted else { return [] }
        var keys = appliedPlan.appleItems.concealed
        guard let mechanism = hider as? MenuBarMechanism, mechanism.isLiveSystemAllowed,
              !mechanism.confirmedAppleHides.isEmpty else { return keys }
        for (key, section) in record.assignment where section != .visible {
            if let item = AppleMenuItems.identify(key), mechanism.confirmedAppleHides.contains(item) { keys.insert(key) }
        }
        return keys
    }

    /// The retained snapshot as it's published, judged by the latest pass's read of the running apps:
    /// - **Its process runs:** the app at its PID files its items under its namespace, so it's published as it is.
    /// - **Its process is gone** (no PID, or one with no running app): its ownerless copy when it has one, else as it is,
    ///   which the liveness filter then drops (a PID-0 snapshot it keeps while its app runs), as before.
    /// - **Its PID was reused** by another app (#263): its ownerless copy when it has one, else the snapshot with no
    ///   process. That isn't how a quit process is treated: the liveness filter keeps a no-process snapshot while its
    ///   app runs, so it's listed while its app runs and another app holds its old PID, and dropped once that PID is
    ///   freed. A press resolves the app's one running process, or is refused. An app with no bundle ID (a name
    ///   namespace) has nothing the filter can keep it by, so it's dropped until a walk lists it again, the safer way.
    /// - **A host's item** (`isJudgedByItsHost`: MenuBarAgent, Control Center and the other Apple hosts) whose process
    ///   isn't its host's own, by the same read (#283): its ownerless copy when #231's conditions hold, else the snapshot
    ///   with no process, whether its PID is gone (a host restart, a reboot), another app's (a reused PID) or a client's
    ///   (the walk files a hosted element with the element's PID). The liveness filter then keeps it while the host's
    ///   bundle runs, and a press resolves the host's one process and presses only the live item the host lists under the
    ///   same key (`exactPressTarget`), or nothing. It leaves when a walk lists its key again or the user moves it to
    ///   Visible; the 30-day prune never reaches it (the host is always installed, and the copy is dated as drawn).
    /// - **Rebrab's own and a generic MenuBarAgent title** (`Item-N`) are published as before #283: the PID check doesn't
    ///   apply to them.
    func published(_ snapshot: MenuBarItem) -> MenuBarItem {
        if AppleMenuItems.identify(snapshot.canonicalIdentifier) != nil, withdrawnAppleIdentifiers.contains(snapshot.canonicalIdentifier) {
            return Self.withoutProcess(snapshot)
        }
        guard let running = ownerlessInputs.running else { return snapshot }
        let namespace = snapshot.tag.namespace
        let pid = snapshot.sourcePID ?? snapshot.ownerPID
        guard !running.isProcess(pid, of: namespace) else { return snapshot }
        if let bundle = namespace.bundleIdentifier {
            let concealed = ownerlessInputs.concealed()
            if concealed.contains(bundle),
               let copy = Self.ownerless(for: snapshot, runningPIDs: running.processIDs(ofBundle: bundle), concealed: concealed)
            {
                return copy
            }
        }
        if Self.isJudgedByItsHost(snapshot.tag) { return Self.withoutProcess(snapshot) }
        return !snapshot.tag.isSystemItem && running.isReused(pid, by: namespace) ? Self.withoutProcess(snapshot) : snapshot
    }

    /// Every retained snapshot as it's published, for a press's sibling count (`PositiveItemIdentity`): the retained
    /// snapshots leave the controller only published. One whose process is gone, or whose PID another app has taken
    /// (#263), names no process here, so it never counts as a sibling of an item that now holds its old PID.
    var publishedRetainedSnapshots: [MenuBarItem] {
        retained.values.map(published)
    }

    /// Whether an item is a host's, judged by whether its host runs rather than by its recorded PID (#283): a host's
    /// namespace (`MenuBarItemTag.isSystemItem`), by tag. So a Rebrab item the walk filed under MenuBarAgent (the copy
    /// `dropDuplicateMenuBarAgentRevends` keeps when Rebrab's own bar doesn't answer) is judged as MenuBarAgent's.
    /// - **Rebrab's own namespace (`.thaw`) is left out.** The plan never hides Rebrab's items, and every walk answers them
    ///   in this process, so a `.thaw` snapshot is asked for only for a key that no longer exists.
    /// - **A generic MenuBarAgent title (`Item-N`, `isControlCenterGenericItem`) is left out.** Its item is transient and
    ///   unmanaged only while it names a process (`MenuBarItem.isTransientControlCenterItem`), so a copy with none would
    ///   become a managed item.
    ///
    /// For SSMenuAgent and screencaptureui the rule is inert: their items are fixed anchors that are never hidden. A
    /// GamePolicyAgent copy is dropped by the liveness filter, as a gone PID was before: its namespace is a name that no
    /// running app reports as its bundle identifier.
    nonisolated static func isJudgedByItsHost(_ tag: MenuBarItemTag) -> Bool {
        tag.isSystemItem && tag.namespace != .thaw && !tag.isControlCenterGenericItem
    }

    /// The snapshot with no process: what a reused PID leaves of it, or a host's item whose process isn't its host's.
    nonisolated static func withoutProcess(_ snapshot: MenuBarItem) -> MenuBarItem {
        MenuBarItem(
            tag: snapshot.tag,
            windowID: snapshot.windowID,
            ownerPID: 0,
            sourcePID: nil,
            bounds: snapshot.bounds,
            title: snapshot.title,
            isOnScreen: snapshot.isOnScreen
        )
    }

    /// The ownerless copy of a retained snapshot, or nil when it needs none. All of these must hold:
    /// - its app is one Standard's assertion leaves out;
    /// - exactly one process of its app runs, so a press can't reach the wrong copy;
    /// - the snapshot's process isn't that one: the app relaunched, or the snapshot was saved by an earlier run of
    ///   Rebrab (the login case) or names a process ID since reused. A PID reused by another copy of the same app is
    ///   that copy's, so it's no ownerless copy's: the app at that PID files its items under the snapshot's namespace.
    ///
    /// A key the walk lists never asks (`RebrabMenuBarBackend.rebucket` takes snapshots only for keys it didn't list).
    nonisolated static func ownerless(for snapshot: MenuBarItem, runningPIDs: [pid_t], concealed: Set<String>) -> MenuBarItem? {
        guard let bundle = snapshot.tag.namespace.bundleIdentifier, concealed.contains(bundle), runningPIDs.count == 1,
              !runningPIDs.contains(snapshot.sourcePID ?? snapshot.ownerPID)
        else { return nil }
        return withoutProcess(snapshot)
    }

    /// Whether item is listed with no process: an ownerless snapshot of a concealed relaunch (#231), a snapshot whose
    /// PID another app now has (#263, `withoutProcess`), or a host's item whose process isn't its host's (#283). The walk
    /// names the process of every item it lists (`MenuBarItemAXProvider`), so only these, and a snapshot saved with no
    /// process by an older build, have none.
    nonisolated static func isOwnerless(_ item: MenuBarItem) -> Bool {
        item.ownerPID == 0 && item.sourcePID == nil
    }
}

/// Debug builds: logs how many ownerless snapshots the published cache carries, by section, when the counts change. Both
/// kinds of no-process snapshot count (`RebrabSectionController.isOwnerless`): a concealed relaunch's and a reused PID's.
/// Counted at publication (`MenuBarItemManager.publishItemCache`), after the liveness filter, so it's what every list shows.
/// Counts only, never an identifier or a title, so a live check sees them without opening Search or the Rebrab Bar, which
/// capture.
@MainActor
enum OwnerlessLog {
    /// The counts last logged. Tests read it.
    private(set) static var last: [MenuBarSectionName: Int] = [:]
    private static let diagLog = DiagLog(category: "Ownerless")

    static func note(_ cache: MenuBarItemCache) {
        #if DEBUG
            let counts = counts(in: cache)
            guard counts != last else { return }
            last = counts
            diagLog.info("ownerless snapshots published: hidden=\(counts[.hidden] ?? 0), alwaysHidden=\(counts[.alwaysHidden] ?? 0)")
        #endif
    }

    /// The ownerless snapshots in each of cache's sections, leaving out the sections with none.
    nonisolated static func counts(in cache: MenuBarItemCache) -> [MenuBarSectionName: Int] {
        var counts: [MenuBarSectionName: Int] = [:]
        for section in MenuBarSectionName.allCases {
            let count = cache[section].count(where: RebrabSectionController.isOwnerless)
            if count > 0 { counts[section] = count }
        }
        return counts
    }
}
