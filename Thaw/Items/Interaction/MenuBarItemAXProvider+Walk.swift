//
//  MenuBarItemAXProvider+Walk.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarModel
import os.lock
import ThawAXCore
import ThawConcurrency

/// The pieces of the walk that decide how many apps are asked at once, in what order and how long
/// each read may take.
nonisolated extension MenuBarItemAXProvider {
    /// Reads of other apps the walk runs at once, process-wide. One after another, about 100 apps outlasted the walk's
    /// budget.
    static let walkConcurrency = 8

    /// More slots, for the required owners of an interactive walk (a move, a click, an appearance read), so a read
    /// still running from a walk it pre-empted can't keep its own app and MenuBarAgent from being read.
    static let reservedWalkSlots = 2

    /// Reads that outlived their slot lease and still haven't returned, at most. Past it a lease isn't written off.
    static let parkedWalkReadCap = 16

    /// The walk's per-read AX timeout, below the app-wide default that presses and moves keep.
    static let walkMessagingTimeout = AXPrimitives.defaultMessagingTimeout

    private static let walkLog = DiagLog(category: "MenuBarItemAXProvider")

    typealias WalkSlots = OwnerSlots<pid_t>

    /// The walk's slots, shared by every walk in the app's process; the AX helper process keeps its own 8. A slot is held
    /// until its read returns, a cancelled walk's reads included, so the walk has at most walkConcurrency reads of other
    /// apps in AX at once (reservedWalkSlots more for an interactive walk's required owners), plus at most
    /// parkedWalkReadCap reads that outlived their lease. An owner has one read at a time until that read returns. Only
    /// the walk's reads take a slot: Thaw's own read (on the main actor), the access-refusal recheck (onReadQueue),
    /// presses and the overflow walk don't.
    static let walkSlots = WalkSlots(shared: walkConcurrency, reserved: reservedWalkSlots, parkedCap: parkedWalkReadCap)

    /// Runs reads that aren't the walk's own, such as the access-refusal recheck, off Swift's shared threads.
    private static let readQueue = DispatchQueue(label: "com.amanthanvi.rebrab.menu-bar-walk", qos: .userInitiated, attributes: .concurrent)

    /// Runs one blocking read on readQueue. The walk's reads run on threads of their own (WalkReader.startThread).
    static func onReadQueue<T: Sendable>(_ read: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            readQueue.async { continuation.resume(returning: read()) }
        }
    }

    /// How the walk lists apps, checks Accessibility and reads one app. Tests pass their own to run it without either.
    struct WalkReader: Sendable {
        var runningApps: @Sendable () -> [NSRunningApplication] = {
            NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        }

        var isTrusted: @Sendable () -> Bool = { AXHelpers.isProcessTrusted() }
        /// How long one app's read may take once it has started, and the least the whole walk gets. Tests widen the
        /// walk's, since it's a wall-clock limit a busy machine misses for reasons the test isn't about.
        var perAppBudget = MenuBarItemAXProvider.perAppWalkBudget
        var minimumBudget = Duration.milliseconds(1500)
        /// How much longer than its budget a read may hold its slot before it's written off (WalkSlots.writeOff).
        var leaseBeyondBudget = Duration.seconds(2)
        /// The apps known to have no extras bar, which the walk leaves out. The default read records into the shared one.
        var absences = MenuBarItemAXProvider.sharedExtrasBarAbsences
        /// The slots the walk's reads take. Tests pass their own, so tests running at once don't share them.
        var slots = MenuBarItemAXProvider.walkSlots
        /// Arms each read's budget and lease. Tests fire their own.
        var timers = WalkTimers.live
        /// Starts a read on a thread of its own, named and at .userInitiated, and says whether it started.
        var startThread: @Sendable (_ name: String, _ body: @escaping @Sendable () -> Void) -> Bool = { name, body in
            let thread = Thread { autoreleasepool { body() } }
            thread.name = name
            // A Thread runs at .default unless told otherwise.
            thread.qualityOfService = .userInitiated
            thread.start()
            return true
        }

        /// Reads one app: its items, whether the read finished, and how its extras-bar lookup failed, if it did. It
        /// stops between children once isOutOfTime says so; a read cut short hasn't finished. Whether a failed lookup
        /// timed out is WalkReadRun.verdict(for:)'s to say.
        var read: @Sendable (
            _ app: NSRunningApplication, _ appBundleID: String, _ ourBundleID: String?, _ formerHosts: Set<String>,
            _ isOutOfTime: @escaping @Sendable () -> Bool
        ) -> WalkReadRun.Read = { app, appBundleID, ourBundleID, formerHosts, isOutOfTime in
            autoreleasepool {
                let collected = MenuBarItemAXProvider.collectApp(
                    runningApp: app,
                    appBundleID: appBundleID,
                    display: nil,
                    displayBounds: nil,
                    ourBundleID: ourBundleID,
                    formerHosts: formerHosts,
                    isOutOfTime: isOutOfTime
                )
                return (collected.raw, collected.completed, collected.failedLookup)
            }
        }

        /// How long a read may hold its slot before it's written off: its budget and leaseBeyondBudget.
        var slotLease: Duration {
            perAppBudget + leaseBeyondBudget
        }
    }

    /// What a walk read's timer is for.
    enum WalkTimerPurpose: Sendable {
        /// The read's budget, armed when it starts.
        case budget
        /// How long it may hold its slot.
        case lease
    }

    /// Arms a walk read's timers off Swift's shared threads, so a busy cooperative pool can't delay one.
    struct WalkTimers: Sendable {
        /// Runs fire after the duration unless the returned cancel runs first. owner is the read's, for tests.
        var schedule: @Sendable (
            _ purpose: WalkTimerPurpose, _ owner: pid_t, _ after: Duration, _ fire: @escaping @Sendable () -> Void
        ) -> (@Sendable () -> Void)

        private static let queue = DispatchQueue(label: "com.amanthanvi.rebrab.menu-bar-walk-timers", qos: .userInitiated)

        static let live = WalkTimers { _, _, after, fire in
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            let (seconds, attoseconds) = after.components
            queue.asyncAfter(deadline: .now() + Double(seconds) + Double(attoseconds) / 1e18) {
                guard !cancelled.withLock({ $0 }) else { return }
                fire()
            }
            return { cancelled.withLock { $0 = true } }
        }
    }

    /// One app's turn in the walk.
    enum ProbeOutcome: Sendable {
        /// The read finished inside its budget.
        case answered(owner: pid_t, appBundleID: String, raw: [RawItem])
        /// The budget ran out first, the read stopped short, or its extras-bar lookup timed out (reason). The read may
        /// still be running: late is its run.
        case timedOut(owner: pid_t, appBundleID: String, late: WalkReadRun, reason: WalkReadRun.Lateness)
        /// The walk was cancelled while the read ran, which still holds its slot.
        case cancelled(owner: pid_t, appBundleID: String, late: WalkReadRun)
        /// No read started: no slot came before the walk's deadline, its owner's earlier read hadn't returned, the walk
        /// was cancelled while it waited, or its thread didn't start. Not a strike, and its retained items stand.
        case notAsked(owner: pid_t, appBundleID: String)
    }

    /// Whether the walk skips an owner that missed its deadline before, logging one that is still not responding.
    static func skipsSlowOwner(_ ownerPID: pid_t, appBundleID: String) -> Bool {
        switch slowResponders.withLock({ $0.decision(for: ownerPID) }) {
        case .probe:
            return false
        case .skipInFlight, .skipCoolingDown:
            return true
        case .probeIfResponsive:
            // Asked outside the lock: a window server round trip, paid only
            // by owners that were slow before.
            guard Bridging.isProcessUnresponsive(ownerPID) else { return false }
            let cooldown = slowResponders.withLock { $0.stillUnresponsive(ownerPID) }
            walkLog.warning("menuBarItems: \(appBundleID) is not responding; skipping it for \(cooldown)")
            return true
        }
    }

    /// Apps with no UI at all, which can't show a menu bar item. The walk asks them last.
    static func backgroundOnlyPIDs(among runningApps: [NSRunningApplication]) -> Set<pid_t> {
        Set(runningApps.filter { $0.activationPolicy == .prohibited }.map(\.processIdentifier))
    }

    /// The extras bar's children, set to the walk's timeout. Elements read from an app take the
    /// app-wide default, which presses and moves keep.
    static func walkChildren(of bar: AXElement) -> [AXElement] {
        bar.setMessagingTimeout(walkMessagingTimeout)
        let children = AXHelpers.children(for: bar)
        for child in children {
            child.setMessagingTimeout(walkMessagingTimeout)
        }
        return children
    }
}
