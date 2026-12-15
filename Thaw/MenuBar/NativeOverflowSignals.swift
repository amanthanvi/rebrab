//
//  NativeOverflowSignals.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel

/// The app's side of macOS's own overflow (M2 S3): where the section controller's answer comes from, and which items
/// macOS has folded behind its chevron. On the main actor it reads only caches: the store's last bar read (or its
/// record of a failed or empty one) and the chevron probe's memo, which counts as nothing once it is older than
/// probeMaxAge, or when a newer bar read of the display disagrees with it (probeAnswer, #306). When either is missing the
/// caller starts warm, which reads both off the main actor.
nonisolated enum NativeOverflowSignals {
    /// How old the chevron probe's memo may be before it counts as no answer.
    static let probeMaxAge: Duration = .seconds(2)

    /// The chevron probe's memo for a display: its reading, and when the walk that made it started.
    typealias Memo = (reading: NativeOverflowReading, readAt: ContinuousClock.Instant)

    /// A bar read that listed items, with when it started and when it ended (MechanismPositionStore.snapshotCache).
    struct StampedRead: Sendable {
        let snapshot: MenuBarSnapshot
        let startedAt: ContinuousClock.Instant
        let endedAt: ContinuousClock.Instant
    }

    /// The probe's reading of a display's strip; nil (a cold or stale memo) is a sweep that didn't finish.
    static func sweep(_ reading: NativeOverflowReading?) -> NativeOverflow.Sweep {
        switch reading {
        case let .present(frames)?: .found(frames)
        case .absent?: .none
        case .unavailable?, nil: .unfinished
        }
    }

    /// The live store in either arrangement: Manual wraps it in ReadOnlyPositionStore.
    @MainActor static func liveStore(_ store: any MenuBarPositionStoring = MenuBarPositionStoreProvider.current.base) -> MechanismPositionStore? {
        if let live = store as? MechanismPositionStore { return live }
        if let readOnly = store as? ReadOnlyPositionStore { return liveStore(readOnly.wrapped) }
        return nil
    }

    /// A test's replacement for the store's cached bar read (`stampedBarRead`), never a read on the main actor.
    @TaskLocal static var barRead: (@MainActor @Sendable () -> MechanismPositionStore.CachedBarRead?)?

    /// A test's replacement for when the evidence `barRead` answers with began (the freshness check of an invalidation).
    @TaskLocal static var barReadStartedAt: (@MainActor @Sendable () -> ContinuousClock.Instant?)?

    /// The store's cached bar read and when its evidence began, from one lookup (cachedOverflowReadStamped), or the test's pair.
    @MainActor static func stampedBarRead() -> (read: MechanismPositionStore.CachedBarRead, startedAt: ContinuousClock.Instant?)? {
        if let barRead { return barRead().map { ($0, barReadStartedAt?()) } }
        guard let cached = liveStore()?.cachedOverflowReadStamped() else { return nil }
        return (cached.read, barReadStartedAt?() ?? cached.startedAt)
    }

    /// The chevron probe's memo for a display, with when its walk started; nil when cold or older than probeMaxAge. The look
    /// uses it only where probeAnswer lets it: not when a newer bar read of the display disagrees. Tests replace it.
    @TaskLocal static var probe: @MainActor @Sendable (CGDirectDisplayID) -> Memo? = {
        MenuBarItemAXProvider.nativeOverflowMemo(on: $0, maxAge: probeMaxAge)
    }

    /// The store's last bar read that listed items, however old, with when it started and ended: what probeAnswer holds a
    /// memo against. Nil after a table write (invalidateSnapshot). Tests replace it, so none reads the live store's cache.
    @TaskLocal static var lastStampedRead: @MainActor @Sendable () -> StampedRead? = {
        liveStore()?.lastStampedBarRead()
    }

    /// Reads what the answer for a display is owed, off the main actor: the store's bar read and the probe's sweep.
    /// Tests replace it.
    @TaskLocal static var warm: @MainActor @Sendable (CGDirectDisplayID) async -> Void = { display in
        await liveStore()?.warmBarRead()
        _ = await MenuBarItemAXProvider.nativeOverflowObservationConcurrent(on: display)
    }

    /// The store's last bar read, however old: what a press checks an item's identity against (HostedPressRule). The same
    /// read as lastStampedRead's. Tests replace it.
    @TaskLocal static var lastRead: @MainActor @Sendable () -> MenuBarSnapshot? = {
        liveStore()?.lastStampedBarRead()?.snapshot
    }

    /// The cached read itself, or nil (no read, or none recent).
    @MainActor static func cachedSnapshot() -> MenuBarSnapshot? {
        if case let .read(snapshot)? = stampedBarRead()?.read { return snapshot }
        return nil
    }

    /// macOS's overflow on the display at displayBounds: the bar read (MenuBarAgent's, of the main display's bar)
    /// where it speaks for that display, else the probe's reading.
    static func state(on displayBounds: CGRect, barRead: MenuBarSnapshot?, probe: NativeOverflowReading?) -> NativeOverflow.State {
        NativeOverflow.state(barRead: barRead.flatMap { NativeOverflow.state(of: $0, on: displayBounds) }, sweep: sweep(probe))
    }

    /// The listing's inputs: the shared observation's bar and table read (BarObservation), the scan pass's own when under a
    /// second old, else a new one taken off the main actor. Nil when either is missing or the bar read lists nothing. Tests
    /// replace it.
    @TaskLocal static var listingInputs: @MainActor @Sendable (MechanismPositionStore) async -> (MenuBarSnapshot, PositionTable)? = { _ in
        let reading = await BarObservation.shared.reading(maxAge: .seconds(1))
        guard let snapshot = reading?.snapshot, let table = reading?.table else { return nil }
        return (snapshot, table)
    }

    /// A fresh bar read and table read, off the main actor, at a user action's boundary (a folded tile's click, Layout's
    /// "Move to Hidden"): never the cache. Nil when either can't be read. Tests replace it.
    @TaskLocal static var freshInputs: @MainActor @Sendable () async -> (store: MechanismPositionStore, snapshot: MenuBarSnapshot, table: PositionTable)? = {
        guard let store = liveStore() else { return nil }
        // A new shared read (BarObservation), or the one in flight: started no earlier than the action's own turn.
        let reading = await BarObservation.shared.refresh()
        guard let snapshot = reading?.snapshot, let table = reading?.table else { return nil }
        return (store, snapshot, table)
    }

    /// The folded matches among items on one fresh read (freshInputs), by canonical identifier, and that read.
    @MainActor static func freshMatches(among items: [MenuBarItem], pid: (MenuBarItem) -> pid_t) async -> (matches: [String: FoldedMatch], read: MenuBarSnapshot?) {
        guard let (store, snapshot, table) = await freshInputs() else { return ([:], nil) }
        let resolved = ItemResolver.resolve(snapshot, table: table)
        let listed = foldedListing(items, snapshot: snapshot, table: table, resolved: resolved, pid: pid) {
            store.resolve($0, in: table, peers: items, forWriting: false, snapshot: snapshot, bar: resolved)
                ?? StandInTableIdentity.listingKey(for: $0, among: items, in: snapshot, table: table)
        }
        return (Dictionary(listed.map { ($0.item.canonicalIdentifier, $0.match) }) { first, _ in first }, snapshot)
    }

    /// Of items, those macOS has folded behind its chevron, item by item, with how each was matched (M2 S3). An item is
    /// listed with `.key` when its key (key, from the same read and table) is unique among items, and the resolver
    /// places that key in the overflow, unambiguously, on an entry of the item's own process, and nowhere on the bar.
    /// The key is doubted when its process's pairing is: a drawn entry of the process carries `.valueMismatch` (a table
    /// written before MenuBarAgent re-laid the bar), the owner's other entries undermine the rank pairing
    /// (`BarOverflow.mayBeSibling`: a drawn sibling sharing a table value, unmatched or mismatched entries), or the entry is
    /// otherwise ambiguous. A doubted item falls back to the process rule below, as if it had no key, so gaining a key never
    /// makes a listed item disappear; a key shared with another item, or drawn on the bar, lists nothing. A drawn sibling is
    /// never listed as folded. (The writer's fail-closed rule that takes a process's every item as overflowed when one of
    /// its overflowed entries has no key isn't used here.)
    ///
    /// An item without a key, or with a doubted one, is listed with `.processOnly` when its process is unique on both
    /// sides: the item is its process's only Visible item, and the read draws exactly one entry for that process, in the
    /// overflow. Seen live: apps whose table names don't match their items' titles (a UUID, a launcher's "Setapp Main", a
    /// positional Item-0) were otherwise never listed. A process-only match is for display only: it never feeds a press, a
    /// commit or a write (HostedPressRule, OutOfRoomWarning, ThawBarItemView's menu).
    static func foldedListing(
        _ items: [MenuBarItem],
        snapshot: MenuBarSnapshot,
        table: PositionTable,
        resolved: ResolvedBar? = nil,
        pid: (MenuBarItem) -> pid_t = { $0.sourcePID ?? $0.ownerPID },
        key: (MenuBarItem) -> ItemKey?
    ) -> [(item: MenuBarItem, match: FoldedMatch)] {
        let resolved = resolved ?? ItemResolver.resolve(snapshot, table: table)
        // A process whose drawn items' keys disagree with where they're drawn (a table written before MenuBarAgent re-laid
        // the bar) has its rank pairing in doubt, overflow side included, which carries no note of its own.
        let doubtful = Set(resolved.items.filter { entry in
            entry.item.kind == .statusItem && entry.ambiguities.contains { if case .valueMismatch = $0 { true } else { false } }
        }.map(\.item.ownerPID))
        let siblingIndex = BarOverflowSiblingIndex(resolved: resolved, table: table)
        let overflowed = resolved.items.filter {
            $0.region == .overflow && $0.ambiguities.allSatisfy { $0 == .overflowOrderUnknown } && !doubtful.contains($0.item.ownerPID)
                && !siblingIndex.mayBeSibling($0)
        }
        let overflowByKey = Dictionary(overflowed.compactMap { entry in entry.key.map { ($0, entry) } }) { first, _ in first }
        let visibleKeys = Set(resolved.items.filter { $0.region == .visible }.compactMap(\.key))
        let keyed = items.map { ($0, key($0)) }
        let uses = Dictionary(grouping: keyed.compactMap(\.1)) { $0 }.mapValues(\.count)
        let itemsPerPID = Dictionary(grouping: items, by: pid).mapValues(\.count)
        let entriesPerPID = Dictionary(grouping: snapshot.items.filter { $0.kind == .statusItem }, by: \.ownerPID)
        let overflowCut = ItemResolver.overflowCut(of: snapshot)
        return keyed.compactMap { item, key -> (item: MenuBarItem, match: FoldedMatch)? in
            if let key {
                // A key shared with another item, or drawn on the bar, lists nothing.
                guard uses[key] == 1, !visibleKeys.contains(key) else { return nil }
                if let entry = overflowByKey[key], entry.item.kind != .statusItem || entry.item.ownerPID == pid(item) {
                    return (item, .key(key))
                }
                // Its key's overflow entry is in doubt: listed by its process, as it would be without a key. Gaining a key
                // never makes a listed item disappear (#76 follow-up, StandInTableIdentity).
            }
            let owner = pid(item)
            guard itemsPerPID[owner] == 1, let entries = entriesPerPID[owner], entries.count == 1,
                  ItemResolver.isInOverflow(entries[0], overflowCut: overflowCut)
            else { return nil }
            return (item, .processOnly)
        }
    }
}

/// How the overflow listing matched an item to macOS's folded entry (NativeOverflowSignals.foldedListing).
nonisolated enum FoldedMatch: Equatable, Sendable {
    /// By its own key, unique and unambiguous on this read.
    case key(ItemKey)
    /// By its process alone: display only, never a press, a commit or a write.
    case processOnly
}

extension MenuBarCapacitySnapshot {
    /// Of items, those under a reserved rect of this display's bar (the Island's right ear): they count as
    /// overflowed, as items behind macOS's chevron do, though macOS draws them there. An item is under it when its
    /// middle is.
    nonisolated func itemsUnderReservation(_ items: [MenuBarItem]) -> [MenuBarItem] {
        let reserved = reservedBounds.filter { displayBounds.contains($0.center) }
        guard !reserved.isEmpty else { return [] }
        return items.filter { item in reserved.contains { $0.contains(item.bounds.center) } }
    }
}

/// Holds back a change of macOS's overflow state until it has stood for `hold`, so a chevron that flickers while the
/// bar re-lays doesn't flap the overflow rebalance and the hint (S3: hysteresis). The first observation, and one made
/// more than `hold` after the last, are reported at once. An unknown observation keeps what was reported and leaves a
/// pending flip as it is; the caller rechecks at `pending.since + hold`, so a flip lands without another observation.
nonisolated struct NativeOverflowFilter: Equatable, Sendable {
    static let hold: Duration = .milliseconds(1500)

    private(set) var reported: NativeOverflow.State?
    private(set) var pending: (state: NativeOverflow.State, since: ContinuousClock.Instant)?
    private(set) var lastObservedAt: ContinuousClock.Instant?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reported == rhs.reported && lhs.pending?.state == rhs.pending?.state && lhs.pending?.since == rhs.pending?.since
            && lhs.lastObservedAt == rhs.lastObservedAt
    }

    /// What to report for an observation made at now.
    mutating func report(_ observed: NativeOverflow.State, at now: ContinuousClock.Instant) -> NativeOverflow.State {
        let previous = lastObservedAt
        lastObservedAt = now
        guard let current = reported, current != .unknown,
              previous.map({ $0.duration(to: now) <= Self.hold }) ?? false
        else {
            // The first answer, or one after a gap longer than the hold: there is nothing recent to hold it against.
            if observed != .unknown || reported == nil {
                reported = observed
                pending = nil
            }
            return reported ?? observed
        }
        if observed == .unknown { return current }
        // The same activity with moved controls is reported at once: only the active/inactive answer is held back.
        if observed.isActive == current.isActive {
            pending = nil
            reported = observed
            return observed
        }
        if let pending, pending.state.isActive == observed.isActive {
            if pending.since.duration(to: now) >= Self.hold {
                reported = observed
                self.pending = nil
            }
        } else {
            pending = (observed, now)
        }
        return reported ?? observed
    }
}
