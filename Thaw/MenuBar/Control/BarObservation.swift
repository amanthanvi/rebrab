//
//  BarObservation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// One read of MenuBarAgent's bar and one read of the order table, taken together off the main actor once per scan pass and
/// tagged with a generation, so the three things that look at the bar after a scan share it instead of each reading on the main
/// actor (the follow-up #76's settlement and #129 deferred):
/// - #86's drawn projection (RebrabSectionController.cacheDidPublish, through `LayoutListingState.read`);
/// - #76's folded classification (NativeOverflowPresence, through `NativeOverflowSignals.listingInputs`);
/// - #129's fold verdict (MenuBarItemManager.ownControlsAreFolded, through retentionVerdict);
/// - #296's stand-in merge proof (RebrabSectionController+StandInMerge, through `StandInMergeEnvironment.reading`).
///
/// A read starts a new generation; a completion whose generation is no longer the latest started, or that an invalidation
/// (a table write, a display change, a MenuBarAgent restart) overtook, is never published. A pass that finds a read in flight
/// joins it. Nothing here writes.
@MainActor
final class BarObservation {
    /// One read pair. snapshot is nil when the bar couldn't be read or listed nothing (an auto-hidden bar's read, which a drawn
    /// bar never gives: it always lists the Clock); table is nil when the table couldn't be read. takenAt is when the read
    /// started, finishedAt when it ended.
    struct Reading: Sendable {
        let generation: Int
        let takenAt: ContinuousClock.Instant
        let finishedAt: ContinuousClock.Instant
        let snapshot: MenuBarSnapshot?
        let table: PositionTable?
    }

    /// The app's one observation. Tests give their own, so other suites' scans and invalidations don't reach it.
    @TaskLocal static var shared = BarObservation()

    /// What reads the pair. Called on the main actor to gather what it needs (whether the live system may be read, whether the
    /// main display's bar is drawn); returns the work to run off the main actor. Tests replace it.
    var source: @MainActor () -> (@Sendable () async -> (MenuBarSnapshot?, PositionTable?))? = BarObservation.liveSource

    /// The last published read, if any.
    private(set) var current: Reading?
    /// The generation of the last read started, or of the last invalidation.
    private(set) var generation = 0
    private var inFlight: (generation: Int, task: Task<Void, Never>)?

    /// Reads the bar and the table off the main actor, or joins the read in flight, and returns what is current after it:
    /// nil when nothing could be read, or when an invalidation overtook the read.
    @discardableResult
    func refresh() async -> Reading? {
        if let inFlight {
            await inFlight.task.value
            return current
        }
        guard let work = source() else {
            generation += 1
            let now = ContinuousClock.now
            current = Reading(generation: generation, takenAt: now, finishedAt: now, snapshot: nil, table: nil)
            return current
        }
        generation += 1
        let started = generation
        let task = Task { @MainActor [weak self] in
            let takenAt = ContinuousClock.now
            // A detached task: the read never runs on the main actor, and the main actor never waits on it but by suspending.
            let (snapshot, table) = await Task.detached(priority: .userInitiated) { await work() }.value
            let finishedAt = ContinuousClock.now
            guard let self else { return }
            if inFlight?.generation == started { inFlight = nil }
            // Older than the current generation (an invalidation since): never published.
            guard started == generation else { return }
            current = Reading(generation: started, takenAt: takenAt, finishedAt: finishedAt, snapshot: snapshot.flatMap { $0.items.isEmpty ? nil : $0 }, table: table)
            NativeOverflowSignals.liveStore()?.seedOverflowRead(current, at: takenAt)
        }
        inFlight = (started, task)
        await task.value
        return current
    }

    /// The current read if it is no older than maxAge, else a new one (refresh).
    func reading(maxAge: Duration) async -> Reading? {
        if let current, current.takenAt.duration(to: .now) < maxAge { return current }
        return await refresh()
    }

    /// Drops the current read and outdates any read in flight: the table was written, the displays changed, or MenuBarAgent
    /// restarted.
    func invalidate() {
        generation += 1
        current = nil
        inFlight = nil
    }

    /// Where items are on the bar, from the current read (the store's own placement, as LayoutBackups.barPlaces gives it): no read
    /// of its own. Nil when there is no current read, or it lacks the bar or the table.
    func barRead(of items: [MenuBarItem]) -> BarRead? {
        guard let current, let snapshot = current.snapshot, let table = current.table, !table.raw.isEmpty else { return nil }
        return MechanismPositionStore(mechanism: .shared).barRead(of: items, snapshot: snapshot, table: table)
    }

    /// The live system's reads: MenuBarAgent's bar through the reader the placement uses, and the order table through its
    /// grant, as MenuBarMechanism.withAccess reaches it. No read while the system may not be read, or while the main display's
    /// bar isn't drawn (auto-hidden, M2 S4).
    static func liveSource() -> (@Sendable () async -> (MenuBarSnapshot?, PositionTable?))? {
        let mechanism = MenuBarMechanism.shared
        guard mechanism.isLiveSystemAllowed, NSScreen.screens.first?.isSystemMenuBarDrawn() != false else { return nil }
        let control = mechanism.control
        let readsTable = mechanism.canReadTable
        return { await readLive(control: control, readsTable: readsTable) }
    }

    /// The live read pair, on the concurrent executor: never the main actor's.
    @concurrent
    nonisolated static func readLive(control: MenuBarController, readsTable: Bool) async -> (MenuBarSnapshot?, PositionTable?) {
        let snapshot = try? control.reader.snapshot()
        let table = readsTable ? try? control.withAccess(.table) { try control.table.read() } : nil
        return (snapshot, table)
    }
}

extension MechanismPositionStore {
    /// barRead(of:) from a read in hand: no read of the bar or the table.
    func barRead(of items: [MenuBarItem], snapshot: MenuBarSnapshot, table: PositionTable) -> BarRead {
        withPinnedSnapshot(snapshot) {
            BarRead(places: barPlaces(among: items, in: table, peers: items), barFrame: snapshot.barFrame)
        }
    }

    /// Takes a shared observation's bar read as the overflow answer's cached read (cachedOverflowRead), unless the store holds a
    /// newer one, so the answer needs no read of its own after a scan. Kept with when the read started and ended.
    func seedOverflowRead(_ reading: BarObservation.Reading?, at takenAt: ContinuousClock.Instant) {
        guard let reading, let snapshot = reading.snapshot, snapshotCache.map({ $0.at <= takenAt }) ?? true else { return }
        snapshotCache = (takenAt, snapshot, reading.finishedAt)
        overflowRead.noReadAt = nil
    }
}
