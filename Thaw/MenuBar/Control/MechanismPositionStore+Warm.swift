//
//  MechanismPositionStore+Warm.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// The bar read macOS's overflow answer goes by (M2 S3), read off the main actor and cached, so the section
/// controller's answer on the main actor only ever reads the cache (NativeOverflowSignals).
extension MechanismPositionStore {
    struct OverflowReadState {
        /// When the last read failed or listed nothing (an auto-hidden bar's): no read, kept as briefly as a read is.
        var noReadAt: ContinuousClock.Instant?
        /// The read in flight, which a second caller waits for rather than starting another.
        var inFlight: Task<Void, Never>?
        /// Bumped when the store drops its read (invalidateSnapshot): a read that started before then keeps nothing.
        var epoch = 0
    }

    /// What the cache says now: a read under maxAge (never an edit's pinned read), no read (one failed or listed
    /// nothing in the last 400 ms), or nil when nothing recent is known and a read is owed (warmBarRead).
    enum CachedBarRead {
        case read(MenuBarSnapshot)
        case noRead
    }

    /// The last bar read that listed items, however old, with when it started and ended. Nil after invalidateSnapshot.
    func lastStampedBarRead() -> NativeOverflowSignals.StampedRead? {
        snapshotCache.map { NativeOverflowSignals.StampedRead(snapshot: $0.snapshot, startedAt: $0.at, endedAt: $0.endedAt) }
    }

    /// The cached read and when its evidence began (the read's start, or the failed read's), from one lookup at one instant: the
    /// slot that answers is the slot that stamps, so a read that expires meanwhile can't borrow a newer failure's start.
    func cachedOverflowReadStamped(
        maxAge: Duration = .seconds(1), at now: ContinuousClock.Instant = .now
    ) -> (read: CachedBarRead, startedAt: ContinuousClock.Instant)? {
        if let snapshotCache, snapshotCache.at.duration(to: now) < maxAge { return (.read(snapshotCache.snapshot), snapshotCache.at) }
        if let noReadAt = overflowRead.noReadAt, noReadAt.duration(to: now) < .milliseconds(400) { return (.noRead, noReadAt) }
        return nil
    }

    func cachedOverflowRead(maxAge: Duration = .seconds(1)) -> CachedBarRead? {
        cachedOverflowReadStamped(maxAge: maxAge)?.read
    }

    /// Reads MenuBarAgent's bar off the main actor, as drawnFrames does, unless the cache already answers (always when
    /// force: a user action's identity check, which reads the bar as it is now), or waits for the read already in
    /// flight (and, when force, reads again after it). A read that lists items is kept as the store's last read; a
    /// failed or empty one is kept as no read. A read the store dropped meanwhile (invalidateSnapshot), or one older than
    /// what the store holds now, keeps nothing.
    func warmBarRead(force: Bool = false) async {
        if let inFlight = overflowRead.inFlight {
            await inFlight.value
            guard force else { return }
        }
        // A recent read, or a recent failed one, already answers.
        guard mechanism.isLiveSystemAllowed, force || cachedOverflowRead() == nil else { return }
        let reader = mechanism.control.reader
        let epoch = overflowRead.epoch
        diagLog.debug("overflow: reading the bar off the main actor")
        let task = Task { @MainActor [weak self] in
            let start = ContinuousClock.now
            let read = await Task.detached(priority: .userInitiated) { try? reader.snapshot() }.value
            let ended = ContinuousClock.now
            guard let self else { return }
            defer { overflowRead.inFlight = nil }
            guard epoch == overflowRead.epoch, snapshotCache.map({ $0.at <= start }) ?? true else { return }
            if let read, !read.items.isEmpty {
                snapshotCache = (start, read, ended)
                overflowRead.noReadAt = nil
            } else {
                overflowRead.noReadAt = start
            }
        }
        overflowRead.inFlight = task
        await task.value
    }

    /// Reads the order table off the main actor, for the overflow listing. Nil when it can't be read.
    /// Nil means unknown, never an empty table: a read that fails is logged once per reason (never the table's values),
    /// and the listing that asked keeps what it had (NativeOverflowPresence).
    func readTableOffMain() async -> PositionTable? {
        guard mechanism.canReadTable else {
            Self.noteTableReadFailure("no usable grant for the table", log: diagLog)
            return nil
        }
        let control = mechanism.control
        // As MenuBarMechanism.withAccess: MenuBarController.withAccess re-resolves the bookmark once if access lapsed.
        let read = await Task.detached(priority: .userInitiated) { () -> Result<PositionTable, any Error> in
            Result { try control.withAccess(.table) { try control.table.read() } }
        }.value
        switch read {
        case let .success(table):
            Self.lastTableReadFailure = nil
            return table
        case let .failure(error):
            if case PreferenceError.accessDenied = error { mechanism.noteAccessLapsed(.table) }
            Self.noteTableReadFailure(Self.reason(of: error), log: diagLog)
            return nil
        }
    }

    /// The last table read failure logged, so each reason is logged once.
    static var lastTableReadFailure: String?

    static func noteTableReadFailure(_ reason: String, log: DiagLog) {
        guard lastTableReadFailure != reason else { return }
        lastTableReadFailure = reason
        log.info("overflow listing: the order table couldn't be read (\(reason)); the listing is unknown until it can")
    }

    /// An error's kind, without any value it carries but a path.
    private static func reason(of error: any Error) -> String {
        if let preference = error as? PreferenceError {
            switch preference {
            case .accessDenied: return "access denied"
            case .unsupported: return "unsupported on this macOS"
            case .synchronizeFailed: return "synchronize failed"
            case .conversion: return "unreadable value"
            }
        }
        return (error as NSError).domain + " " + String((error as NSError).code)
    }
}
