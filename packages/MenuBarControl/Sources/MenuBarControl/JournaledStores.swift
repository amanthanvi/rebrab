import Foundation
import os
import MenuBarControlCore

public enum WriteError: Error, Equatable, CustomStringConvertible {
    /// The table kept changing rank between the planning read and the pre-write read.
    case unstable(attempts: Int, changed: [String])
    /// A plan produced a value Rebrab must not write.
    case unwritable(PositionChange, reason: String)
    /// The read-back did not show the write.
    case notApplied(key: String, expected: PlistValue?, found: PlistValue?)
    /// The read does not look like MenuBarAgent's table (no Clock entry): a refused read comes back empty, and
    /// writing on top of it would erase every other entry.
    case implausibleTable(entries: Int)
    case implausibleTrackedList
    case externalTrackedChange(bundleID: String)
    /// Authorization (e.g., live Accessibility trust or lane hold) lapsed before the preference write ran.
    case unauthorized(String)

    public var description: String {
        switch self {
        case .unstable(let attempts, let changed): "the table kept changing (\(attempts) attempts; changed: \(changed.prefix(5).joined(separator: ", ")))"
        case .unwritable(let change, let reason): "refusing to write \(change): \(reason)"
        case .notApplied(let key, let expected, let found): "\(key) reads back \(String(describing: found)), expected \(String(describing: expected))"
        case .externalTrackedChange(let bundleID): "\(bundleID) was changed in System Settings"
        case .implausibleTrackedList: "refusing to replay: the Control Center app list is empty while the journal tracks apps (access refused or list missing)"
        case .implausibleTable(let entries): "refusing to write: the table read has \(entries) entries and no module:Clock (access refused or not yet created)"
        case .unauthorized(let reason): "refusing to write: \(reason)"
        }
    }
}

/// The position table with Rebrab's write rules. Every write, restore and forget holds the mechanism lock
/// (shared with every other Rebrab process) from the first read to the read-back, and releases it before any
/// Accessibility confirmation.
public struct PositionTableStore: Sendable {
    public let preferences: any PreferenceStore
    public let container: PreferenceContainer
    public let journal: JournalStore
    public let writer: String
    public let maxAttempts: Int

    public var lock: MechanismLock { journal.lock }

    public init(preferences: any PreferenceStore, container: PreferenceContainer = .menuBar(), journal: JournalStore,
                writer: String = BuildIdentity.current, maxAttempts: Int = 3) {
        self.preferences = preferences
        self.container = container
        self.journal = journal
        self.writer = writer
        self.maxAttempts = max(1, maxAttempts)
    }

    public struct Outcome: Sendable {
        public var changes: [PositionChange]
        /// The table as read immediately before the write.
        public var before: PositionTable
        /// The table as written.
        public var intended: PositionTable
        public var readBack: PositionTable
        public var attempts: Int
    }

    public func read() throws -> PositionTable {
        try PositionTable(plist: preferences.read(PositionTable.preferenceKey, in: container))
    }

    /// A read to write on top of: it must contain the Clock, or the write would replace the table.
    func readForWriting() throws -> PositionTable {
        let table = try read()
        guard table[.clock] != nil else { throw WriteError.implausibleTable(entries: table.raw.count) }
        return table
    }

    /// Reads, plans, re-reads just before writing and writes. If a key that is not being moved was added,
    /// removed or changed rank between the two reads, plans again (up to maxAttempts) and then fails. Ranks,
    /// not values, are compared: MenuBarAgent normalizes values after layouts. The read-back must show every
    /// changed entry between the same neighbours as written.
    ///
    /// - Parameters:
    ///   - rankScope: the keys drawn now. A changed drawn key must read back between the same drawn neighbours;
    ///     any other changed key must read back exactly (nil: every key counts as undrawn).
    ///   - journaling: false for restore, whose writes undo journal entries instead of adding them.
    @discardableResult
    public func write(plan: (PositionTable) throws -> [PositionChange], rankScope: Set<ItemKey>? = nil,
                      journaling: Bool = true, originals: ((PositionTable) -> PositionTable)? = nil,
                      temporaryPosition: TemporaryPosition? = nil,
                      authorizeBeforeWrite: (@Sendable () throws -> Void)? = nil) throws -> Outcome {
        try lock.withLock {
            try authorizeBeforeWrite?()
            var lastChanged: [String] = []
            for attempt in 1...maxAttempts {
                try authorizeBeforeWrite?()
                let planned = try readForWriting()
                let first = try plan(planned)
                if first.isEmpty { return Outcome(changes: [], before: planned, intended: planned, readBack: planned, attempts: attempt) }
                try validate(first, against: planned, originals: originals?(planned))
                let fresh = try readForWriting()
                let moved = Set(first.map(\.key))
                guard Set(fresh.keys).subtracting(moved) == Set(planned.keys).subtracting(moved),
                      fresh.hasSameRanks(as: planned, excluding: moved) else {
                    lastChanged = fresh.changedKeys(comparedTo: planned, excluding: moved).map(\.rawValue).sorted()
                    continue
                }
                // Plan again on the read taken just before the write, so moved values sit between current neighbours.
                let changes = try plan(fresh)
                guard Set(changes.map(\.key)) == moved else { continue }
                try validate(changes, against: fresh, originals: originals?(fresh))
                try authorizeBeforeWrite?()
                let intended = fresh.applying(changes)
                var preJournal: Journal?
                if journaling {
                    preJournal = try journal.load()
                    try journal.update { state in
                        if let temporaryPosition {
                            guard state.pendingPosition == nil, changes == [temporaryPosition.move],
                                  temporaryPosition.before == fresh.raw.compactMapValues(\.number)
                            else { throw WriteError.unauthorized("position changed or a presentation is still pending") }
                        }
                        state.recordTableWrite(before: fresh, changes: changes, writer: writer)
                        if let temporaryPosition { state.markTemporaryPosition(temporaryPosition) }
                    }
                }
                do {
                    try authorizeBeforeWrite?()
                } catch {
                    if let preJournal { try? journal.update { $0 = preJournal } }
                    throw error
                }
                do {
                    try preferences.write(intended.plist, forKey: PositionTable.preferenceKey, in: container)
                    let back = try confirmWrite(changes, in: intended, rankScope: rankScope)
                    return Outcome(changes: changes, before: fresh, intended: intended, readBack: back, attempts: attempt)
                } catch {
                    throw WriteErrorEvidence(underlying: error, planned: changes, possiblyTouched: changes)
                }
            }
            throw WriteError.unstable(attempts: maxAttempts, changed: lastChanged)
        }
    }

    private func confirmWrite(_ changes: [PositionChange], in intended: PositionTable, rankScope: Set<ItemKey>?) throws -> PositionTable {
        let back = try read()
        // Undrawn values are never rewritten by MenuBarAgent: they must read back exactly. Drawn ones may
        // already have been renormalized, so their rank among the drawn keys is checked (and AX confirms).
        let drawnScope = rankScope.map { $0.union(changes.map(\.key)) }
        for change in changes {
            let found = back.raw[change.key.rawValue]
            guard let to = change.to else {
                guard found == nil else { throw WriteError.notApplied(key: change.key.rawValue, expected: nil, found: found) }
                continue
            }
            if let drawnScope, rankScope?.contains(change.key) == true {
                guard let (left, right) = intended.neighbours(of: change.key, among: drawnScope),
                      back.holdsRank(of: change.key, left: left, right: right) else {
                    throw WriteError.notApplied(key: change.key.rawValue, expected: .real(to), found: found)
                }
            } else if back[change.key] != to {
                throw WriteError.notApplied(key: change.key.rawValue, expected: .real(to), found: found)
            }
        }
        return back
    }

    /// - Parameter originals: a restore may write an entry's original value back exactly (MenuBarAgent's own,
    ///   possibly fractional); every other value must be a non-negative whole number.
    func validate(_ changes: [PositionChange], against table: PositionTable, originals: PositionTable? = nil) throws {
        let floor = table.floor
        let intended = table.applying(changes)
        for change in changes {
            if change.key.isPinned { throw WriteError.unwritable(change, reason: "pinned item") }
            if case .other = change.key { throw WriteError.unwritable(change, reason: "unknown key shape") }
            let isOriginal = change.to != nil && originals?[change.key] == change.to
            guard change.isWritable || isOriginal else { throw WriteError.unwritable(change, reason: "not a non-negative whole number") }
            // No value may tie any other key, drawn or not, except an original tying a key that held the same
            // value in the original table too.
            if let to = change.to, let other = intended.raw.first(where: { entry in
                entry.key != change.key.rawValue && entry.value.number == to
                    && !(isOriginal && originals?[ItemKey(entry.key)] == to)
            }) {
                throw WriteError.unwritable(change, reason: "ties \(other.key)")
            }
            if let to = change.to, to <= floor {
                throw WriteError.unwritable(change, reason: "at or below Control Center (\(String(format: "%g", floor)))")
            }
        }
    }

    /// Removes entries for items that are not on the bar. Not journaled: MenuBarAgent creates an entry again
    /// the next time the item appears. Refuses keys with a pending journal entry.
    public func forget(_ keys: [ItemKey], present: Set<ItemKey>, authorizeBeforeWrite: (@Sendable () throws -> Void)? = nil) throws -> [PositionChange] {
        try lock.withLock {
            try authorizeBeforeWrite?()
            let pending = try journal.load().table
            for key in keys {
                let refusal = PositionChange(key: key, from: nil, to: nil)
                if present.contains(key) { throw WriteError.unwritable(refusal, reason: "the item is on the bar") }
                if pending.touched[key.rawValue] != nil { throw WriteError.unwritable(refusal, reason: "restore it first") }
                if key.isPinned { throw WriteError.unwritable(refusal, reason: "pinned item") }
            }
            let fresh = try readForWriting()
            let changes = keys.compactMap { key in fresh[key].map { PositionChange(key: key, from: $0, to: nil) } }
            guard !changes.isEmpty else { return [] }
            try authorizeBeforeWrite?()
            try preferences.write(fresh.applying(changes).plist, forKey: PositionTable.preferenceKey, in: container)
            let back = try read()
            if let left = changes.first(where: { back[$0.key] != nil }) {
                throw WriteError.notApplied(key: left.key.rawValue, expected: nil, found: back.raw[left.key.rawValue])
            }
            return changes
        }
    }

    /// The result of an external-backup restore (`restore(toBaseline:)`).
    public struct RestoreOutcome: Sendable {
        public var replayed: [RestorePlan.Replay]
        public var skipped: [RestorePlan.Skip]
        public var intended: PositionTable?
        public var changes: [PositionChange] = []
    }

    /// The result of "restore original layout".
    public struct OrderRestoreOutcome: Sendable {
        /// Every entry written.
        public var changes: [PositionChange] = []
        /// Snapshot keys put back to their snapshot value.
        public var restored: [ItemKey] = []
        /// Keys first seen after the snapshot, placed after their snapshot predecessor.
        public var placed: [ItemKey] = []
        /// Keys left as they are, with why (the journal is still cleared once the restore is confirmed).
        public var leftInPlace: [RestorePlan.Skip] = []
        /// The table as written (nil when nothing was written).
        public var intended: PositionTable?
        /// The journal as the restore read it, for clearing it only if unchanged since.
        public var journalRead = Journal()
    }

    /// "Restore original layout": puts the menu bar back to how it was before Rebrab first changed it, undoing
    /// later moves, in one planned write through the normal writer.
    ///
    /// - Every snapshot key still in the table that no longer holds its snapshot value gets it back. If the
    ///   Clock widened since (Control Center's value, the floor, rose), every snapshot value is shifted up by
    ///   the same amount, so nothing lands at or below Control Center. Pinned keys and keys of an unknown
    ///   shape are left as they are (noted).
    /// - Every key not in the snapshot goes right after its nearest snapshot predecessor (for a key Rebrab
    ///   moved: the one recorded when it first moved it; otherwise: the one left of it now), or, without one,
    ///   right before its nearest snapshot successor, through the planner, so it keeps its place and never
    ///   ties. A key that cannot be placed stays where it is (noted).
    ///
    /// The restore fails before writing and changes nothing, or writes and is read back. With `clearJournal`,
    /// the order journal is then cleared; the controller passes false and clears it after AX confirms.
    /// - Parameter present: the drawn keys, for the read-back check (undrawn keys must read back exactly).
    public func restore(present: Set<ItemKey>? = nil, clearJournal: Bool = true,
                        authorizeBeforeWrite: (@Sendable () throws -> Void)? = nil) throws -> OrderRestoreOutcome {
        try lock.withLock {
            try authorizeBeforeWrite?()
            let journalValue = try journal.load()
            guard let raw = journalValue.table.original, !journalValue.table.isEmpty else {
                if !journalValue.table.isEmpty || journalValue.table.original != nil { try journal.update { $0.clearTable() } }
                return OrderRestoreOutcome(journalRead: journalValue)
            }
            let snapshot = PositionTable(raw: raw)
            let late = journalValue.lateKeys
            let touched = Set(journalValue.table.touched.keys.map(ItemKey.init))
            var plan = OrderRestorePlan()
            let written = try write(plan: { table in
                plan = try Self.orderRestore(in: table, snapshot: snapshot, late: late, touched: touched)
                return plan.changes
            }, rankScope: present, journaling: false, originals: { Self.targets(snapshot, for: $0) }, authorizeBeforeWrite: authorizeBeforeWrite)
            if clearJournal { try journal.update { $0.clearTable() } }
            return OrderRestoreOutcome(changes: written.changes, restored: plan.restored, placed: plan.placed,
                                       leftInPlace: plan.leftInPlace, intended: written.changes.isEmpty ? nil : written.intended,
                                       journalRead: journalValue)
        }
    }

    /// Clears the order journal after a restore was confirmed, only if nobody changed the journal since the
    /// restore read it. Returns whether it cleared.
    public func clearOrderJournal(ifUnchangedFrom read: Journal) throws -> Bool {
        try lock.withLock {
            guard try journal.load() == read else { return false }
            try journal.update { $0.clearTable() }
            return true
        }
    }

    struct OrderRestorePlan: Sendable {
        var changes: [PositionChange] = []
        var restored: [ItemKey] = []
        var placed: [ItemKey] = []
        var leftInPlace: [RestorePlan.Skip] = []
    }

    /// The snapshot values restore writes: shifted up by however much Control Center's value (the floor) rose.
    static func targets(_ snapshot: PositionTable, for table: PositionTable) -> PositionTable {
        let shift = table.floor - snapshot.floor
        guard shift > 0 else { return snapshot }
        return PositionTable(raw: snapshot.raw.reduce(into: [:]) { out, entry in
            out[entry.key] = ItemKey(entry.key).isPinned ? entry.value : entry.value.number.map { .real($0 + shift) } ?? entry.value
        })
    }

    /// Plans the restore on `table`.
    static func orderRestore(in table: PositionTable, snapshot: PositionTable,
                             late: [(key: ItemKey, predecessor: ItemKey?, firstValue: Double?)],
                             touched: Set<ItemKey> = []) throws -> OrderRestorePlan {
        var plan = OrderRestorePlan()
        let targets = targets(snapshot, for: table)
        var raw = table.raw
        for (rawKey, value) in targets.raw where raw[rawKey] != nil && raw[rawKey] != value {
            let key = ItemKey(rawKey)
            if key.isPinned { continue }
            if case .other = key { plan.leftInPlace.append(.init(key: rawKey, reason: "unknown key shape; left as it is")); continue }
            guard let number = value.number, number > table.floor else {
                plan.leftInPlace.append(.init(key: rawKey, reason: "its snapshot value is at or below Control Center; left as it is"))
                continue
            }
            raw[rawKey] = value
            plan.restored.append(key)
        }
        plan.restored.sort()
        var working = PositionTable(raw: raw)

        // Keys not in the snapshot: where each goes, by its nearest snapshot neighbour.
        let snapshotKeys = Set(snapshot.keys)
        let currentOrder = table.leftToRight.map(\.key)
        let lateByKey = Dictionary(uniqueKeysWithValues: late.map { ($0.key, $0) })
        var afterGroups: [ItemKey: [ItemKey]] = [:], beforeGroups: [ItemKey: [ItemKey]] = [:]
        // Late keys first (in their recorded order), then the others in their current order.
        let lateOrder = late.map(\.key).filter { table[$0] != nil && !snapshotKeys.contains($0) }
        let others = currentOrder.filter { !snapshotKeys.contains($0) && lateByKey[$0] == nil && !$0.isPinned }
        for key in lateOrder + others {
            if case .other = key { continue }
            let index = currentOrder.firstIndex(of: key)!
            // Nearest snapshot neighbour Rebrab did not move (one it moved would drag this key along), else any.
            func nearest(_ side: some Sequence<ItemKey>) -> ItemKey? {
                let candidates = side.filter(snapshotKeys.contains)
                return candidates.first { !touched.contains($0) } ?? candidates.first
            }
            let predecessor = lateByKey[key].map { $0.predecessor } ?? nearest(currentOrder[..<index].reversed())
            if let predecessor, working[predecessor] != nil {
                afterGroups[predecessor, default: []].append(key)
            } else if let successor = nearest(currentOrder[(index + 1)...]) {
                beforeGroups[successor, default: []].append(key)
            } else {
                plan.leftInPlace.append(.init(key: key.rawValue, reason: "no snapshot item next to it; left where it is"))
            }
        }
        func place(_ key: ItemKey, _ placement: Placement, _ anchor: ItemKey) -> Bool {
            do {
                let changes = try PositionPlanner.move(key, placement, anchor, in: working)
                guard changes.allSatisfy({ $0.key == key }) else {
                    plan.leftInPlace.append(.init(key: key.rawValue, reason: "no room \(placement.rawValue) \(anchor.rawValue) without moving others; left where it is"))
                    return false
                }
                working = working.applying(changes)
                if !changes.isEmpty || lateByKey[key] != nil { plan.placed.append(key) }
                return true
            } catch {
                plan.leftInPlace.append(.init(key: key.rawValue, reason: "cannot place it \(placement.rawValue) \(anchor.rawValue) (\(error)); left where it is"))
                return false
            }
        }
        for (predecessor, keys) in afterGroups.sorted(by: { $0.key < $1.key }) {
            var anchor = predecessor
            for key in keys where place(key, .after, anchor) { anchor = key }
        }
        for (successor, keys) in beforeGroups.sorted(by: { $0.key < $1.key }) {
            var anchor = successor
            for key in keys.reversed() where place(key, .before, anchor) { anchor = key }
        }
        // A restored snapshot value that ties a key which stays (pinned, unknown shape, left in place) would make
        // the whole write fail: leave that snapshot key as it is instead, so the rest restores.
        var reverted = true
        while reverted {
            reverted = false
            for key in plan.restored {
                guard let value = working[key], let other = working.raw.first(where: { entry in
                    entry.key != key.rawValue && entry.value.number == value && targets[ItemKey(entry.key)] != value
                }) else { continue }
                working = PositionTable(raw: working.raw.merging([key.rawValue: table.raw[key.rawValue]!]) { $1 })
                plan.restored.removeAll { $0 == key }
                plan.leftInPlace.append(.init(key: key.rawValue, reason: "its snapshot value ties \(other.key), which stays; left as it is"))
                reverted = true
                break
            }
        }
        plan.placed.sort()
        plan.changes = working.changedKeys(comparedTo: table).sorted().map { key in
            PositionChange(key: key, from: table[key], to: working[key])
        }
        return plan
    }

    struct Repair: Sendable {
        var changes: [PositionChange] = []
        var skipped: [RestorePlan.Skip] = []
    }

    /// Saved values to put back for untouched entries: drawn, not pinned, different from the saved table, and
    /// with the same neighbours among the drawn untouched saved keys in both tables. A replay is dropped when
    /// it would change the order of the drawn keys that are not being restored (including touched keys that
    /// were moved by someone else, and drawn keys the saved table lacks), or tie with one of them.
    static func repairs(in table: PositionTable, saved: PositionTable, touched: Set<ItemKey>, restoring: Set<ItemKey>,
                        present: Set<ItemKey>) -> Repair {
        let drawn = present.intersection(table.keys)
        let drawnUntouched = drawn.subtracting(touched)
        let scope = drawnUntouched.intersection(saved.keys)
        let protected = drawn.subtracting(restoring)
        var repair = Repair()
        var replays: [ItemKey: Double] = [:]
        for key in Set(saved.keys).intersection(table.keys).subtracting(touched).sorted()
        where table.raw[key.rawValue] != saved.raw[key.rawValue] {
            guard drawnUntouched.contains(key) else { repair.skipped.append(.init(key: key.rawValue, reason: "not on the bar")); continue }
            guard !key.isPinned, let value = saved[key] else { repair.skipped.append(.init(key: key.rawValue, reason: "pinned item")); continue }
            let was = saved.neighbours(of: key, among: scope), now = table.neighbours(of: key, among: scope)
            if was?.left == now?.left, was?.right == now?.right {
                replays[key] = value
            } else {
                repair.skipped.append(.init(key: key.rawValue, reason: "moved since the saved table"))
            }
        }
        let order = { (t: PositionTable) in t.leftToRight.map(\.key).filter(protected.contains) }
        let current = order(table)
        while !replays.isEmpty {
            let intended = table.applying(replays.map { PositionChange(key: $0.key, from: table[$0.key], to: $0.value) })
            let intendedOrder = order(intended)
            // A tie with another protected key is a reorder too: MenuBarAgent's tie order is not ours.
            let ties = replays.keys.filter { key in protected.contains { $0 != key && intended[$0] == replays[key] } }
            var culprits = replays.keys.filter { intendedOrder.firstIndex(of: $0) != current.firstIndex(of: $0) } + ties
            guard intendedOrder != current || !ties.isEmpty else { break }
            if culprits.isEmpty { culprits = [replays.keys.sorted().last!] }
            for key in Set(culprits) {
                replays[key] = nil
                repair.skipped.append(.init(key: key.rawValue, reason: "putting it back would reorder the bar"))
            }
        }
        repair.changes = replays.sorted { $0.key < $1.key }.map { PositionChange(key: $0.key, from: table[$0.key], to: $0.value) }
        return repair
    }

    /// Puts back values from an external saved table (a backup taken before Rebrab ran, or another manager's
    /// backup), with the same rule and writer as the untouched-entry repair of `restore`.
    public func restore(toBaseline baseline: PositionTable, present: Set<ItemKey>) throws -> RestoreOutcome {
        try lock.withLock {
            var repair = Repair()
            let written = try write(plan: { table in
                repair = Self.repairs(in: table, saved: baseline, touched: [], restoring: [], present: present)
                return repair.changes
            }, journaling: false, originals: { _ in baseline })
            return RestoreOutcome(replayed: repair.changes.map { .init(key: $0.key.rawValue, value: $0.to.map(PlistValue.real)) },
                                  skipped: repair.skipped, intended: written.changes.isEmpty ? nil : written.intended,
                                  changes: written.changes)
        }
    }
}

/// trackedApplications with the same rules: lock, read before write, change only isAllowed of one app, keep
/// every other pair and field as read, back the list up and journal before writing, read back after.
public struct AppAllowanceStore: Sendable {
    public let preferences: any PreferenceStore
    public let container: PreferenceContainer
    public let journal: JournalStore
    public let writer: String
    public let maxAttempts: Int
    /// Where a copy of the list goes before each write that changes it; nil keeps none.
    public let backups: ControlCenterListBackups?

    public var lock: MechanismLock { journal.lock }

    public init(preferences: any PreferenceStore, container: PreferenceContainer = .controlCenter(), journal: JournalStore,
                writer: String = BuildIdentity.current, maxAttempts: Int = 3, backups: ControlCenterListBackups? = nil) {
        self.preferences = preferences
        self.container = container
        self.journal = journal
        self.writer = writer
        self.maxAttempts = max(1, maxAttempts)
        self.backups = backups
    }

    /// Keeps a copy of the list as read just before a write. A copy that can't be written stops a write that
    /// could switch an app off (or forget one); one that only switches apps back on is logged and goes ahead. A
    /// restore that would do both replays only its switch-ons then (restore), so an unwritable backup folder never
    /// stops Rebrab's hides being undone.
    func backUp(_ list: TrackedApplications, before updated: TrackedApplications) throws {
        guard let backups else { return }
        do {
            try backups.save(list.plist())
        } catch where list.onlySwitchesOn(to: updated) {
            Self.log.error("No copy of trackedApplications before a restore-only write; writing anyway: \(String(describing: error), privacy: .public)")
        }
    }

    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab", category: "ControlCenterListBackups")

    public func read() throws -> TrackedApplications {
        try TrackedApplications(plist: preferences.read(TrackedApplications.preferenceKey, in: container))
    }

    public struct Outcome: Sendable {
        public var bundleID: String
        public var previous: Bool
        public var allowed: Bool
        public var changed: Bool
    }

    /// - Parameter temporary: a reveal for `present`; the journal keeps treating the app as hidden.
    /// - Parameter respectingExternalChanges: Automatic apply and replay leave external values alone.
    /// - Parameter canResolve: Replay keeps a verified entry when its plan has changed.
    public func setAllowed(
        _ allowed: Bool,
        bundleID: String,
        temporary: Bool = false,
        respectingExternalChanges: Bool = false,
        authorizeBeforeWrite: (@Sendable () throws -> Void)? = nil,
        canResolve: () -> Bool = { true }
    ) throws -> Outcome {
        try lock.withLock {
            try authorizeBeforeWrite?()
            for _ in 1...maxAttempts {
                try authorizeBeforeWrite?()
                let planned = try readForSwitchWrite()
                guard let previous = planned.isAllowed(bundleID: bundleID) else { throw TrackedApplications.CodecError.notTracked(bundleID) }
                if respectingExternalChanges, let entry = try journal.load().tracked[bundleID], !entry.holdsRebrabValue(.bool(previous)) {
                    throw WriteError.externalTrackedChange(bundleID: bundleID)
                }
                if previous == allowed {
                    // Nothing is written, so a revocation at this read leaves the journal as it is.
                    try authorizeBeforeWrite?()
                    try journal.update { $0.verifyTrackedValue(bundleID: bundleID, value: previous, resolve: !temporary && canResolve()) }
                    return Outcome(bundleID: bundleID, previous: previous, allowed: allowed, changed: false)
                }
                var updated = planned
                try updated.setAllowed(allowed, bundleID: bundleID)
                let fresh = try readForSwitchWrite()
                guard fresh == planned else { continue }
                try authorizeBeforeWrite?()
                try backUp(fresh, before: updated)
                let change = SwitchWrite(bundleID: bundleID, previous: previous, allowed: allowed, temporary: temporary)
                try writeSwitches(updated, changes: [change], authorize: authorizeBeforeWrite, canResolve: canResolve)
                return Outcome(bundleID: bundleID, previous: previous, allowed: allowed, changed: true)
            }
            throw WriteError.unstable(attempts: maxAttempts, changed: [TrackedApplications.preferenceKey])
        }
    }

    private struct SwitchWrite {
        let bundleID: String
        let previous: Bool
        let allowed: Bool
        var temporary = false
    }

    private func writeSwitches(
        _ updated: TrackedApplications,
        changes: [SwitchWrite],
        authorize: (() throws -> Void)? = nil,
        canResolve: () -> Bool = { true },
        beforeConfirm: (() throws -> Void)? = nil
    ) throws {
        let before = try journal.load()
        try journal.update { value in
            for change in changes {
                value.beginTrackedWrite(
                    bundleID: change.bundleID, previous: change.previous, intended: change.allowed, writer: writer, temporary: change.temporary
                )
            }
        }
        do {
            try authorize?()
        } catch {
            try? journal.update { $0 = before }
            throw error
        }
        do {
            try preferences.requireWriteAccess(in: container)
        } catch {
            // The adapter refused before setting anything: the switches are as read, whether or not they can be read now.
            try? journal.update { $0 = before }
            throw error
        }
        do {
            try preferences.write(updated.plist(), forKey: TrackedApplications.preferenceKey, in: container)
        } catch PreferenceError.accessDenied(let path) {
            // A refusal from the write itself may follow the setter: only a read showing every previous value undoes the intent.
            if let observed = try? read(), changes.allSatisfy({ observed.isAllowed(bundleID: $0.bundleID) == $0.previous }) {
                try? journal.update { $0 = before }
            }
            throw PreferenceError.accessDenied(path: path)
        }
        let back = try readForSwitchWrite()
        // A caller's write-boundary check runs before the journal records the read-back; a refusal keeps the intent.
        try beforeConfirm?()
        let unverified = changes.filter { back.isAllowed(bundleID: $0.bundleID) != $0.allowed }
        // Each switch the read-back shows is confirmed; only the others keep their intent.
        try journal.update { value in
            for change in changes where !unverified.contains(where: { $0.bundleID == change.bundleID }) {
                value.verifyTrackedValue(bundleID: change.bundleID, value: change.allowed, resolve: !change.temporary && canResolve())
            }
        }
        if let change = unverified.first {
            let found = back.isAllowed(bundleID: change.bundleID)
            throw WriteError.notApplied(key: change.bundleID, expected: .bool(change.allowed), found: found.map(PlistValue.bool))
        }
    }

    private func readForSwitchWrite() throws -> TrackedApplications {
        let current = try read()
        if current.pairs.isEmpty, try !journal.load().tracked.isEmpty {
            throw WriteError.implausibleTrackedList
        }
        return current
    }

    /// Removes the pairs of an app that is not running. Not journaled: Control Center tracks the app again
    /// the next time it shows an item. Refuses an app with a pending journal entry.
    public func forget(bundleID: String, isRunning: Bool) throws -> Int {
        try lock.withLock {
            let refusal = PositionChange(key: .other(bundleID), from: nil, to: nil)
            if isRunning { throw WriteError.unwritable(refusal, reason: "the app is running") }
            if try journal.load().tracked[bundleID] != nil { throw WriteError.unwritable(refusal, reason: "restore it first") }
            let fresh = try read()
            var updated = fresh
            updated.pairs.removeAll { $0.bundleID == bundleID }
            let removed = fresh.pairs.count - updated.pairs.count
            guard removed > 0 else { return 0 }
            try backUp(fresh, before: updated)
            try preferences.write(updated.plist(), forKey: TrackedApplications.preferenceKey, in: container)
            guard try read().isAllowed(bundleID: bundleID) == nil else {
                throw WriteError.notApplied(key: bundleID, expected: nil, found: .string("still tracked"))
            }
            return removed
        }
    }

    public struct RestoreOutcome: Sendable {
        public var replayed: [RestorePlan.Replay]
        public var skipped: [RestorePlan.Skip]
        public var alreadyRestored: [String] = []
        /// No copy of the list could be kept before the write: only switch-ons were written.
        public var noCopyKept = false
        /// The skipped entries that stay in the journal for a later restore (a switch-off a selected restore or a
        /// missing copy left unwritten, or an app missing from the list); every other skipped entry was dropped from it.
        public var keptInJournal: Set<String> = []

        public init(
            replayed: [RestorePlan.Replay],
            skipped: [RestorePlan.Skip],
            alreadyRestored: [String] = [],
            noCopyKept: Bool = false,
            keptInJournal: Set<String> = []
        ) {
            self.replayed = replayed
            self.skipped = skipped
            self.alreadyRestored = alreadyRestored
            self.noCopyKept = noCopyKept
            self.keptInJournal = keptInJournal
        }
    }

    /// Replays entries that still hold Rebrab's value; drops entries already at their original value; lists
    /// entries changed since and drops them.
    ///
    /// - Parameter selected: when given, only these entries, and of them only those that switch an app back on:
    ///   one whose original value is anything but on is listed as skipped and stays in the journal.
    public func restore(
        force: Bool = false,
        only selected: Set<String>? = nil,
        beforeWrite: (() throws -> Void)? = nil
    ) throws -> RestoreOutcome {
        try lock.withLock {
            var journalValue = try journal.load()
            if let selected { journalValue.tracked = journalValue.tracked.filter { selected.contains($0.key) } }
            guard !journalValue.tracked.isEmpty else { return RestoreOutcome(replayed: [], skipped: []) }
            let fresh = try read()
            guard !fresh.pairs.isEmpty else { throw WriteError.implausibleTrackedList }
            var plan = journalValue.trackedRestorePlan(current: { fresh.isAllowed(bundleID: $0).map(PlistValue.bool) }, force: force)
            var updated = fresh
            var done: [RestorePlan.Replay] = []
            var kept = Set(plan.skipped.map(\.key).filter { fresh.isAllowed(bundleID: $0) == nil })
            for replay in plan.replay {
                if selected != nil, replay.value != .bool(true) {
                    plan.skipped.append(.init(key: replay.key, reason: "restoring it would switch the app off"))
                    kept.insert(replay.key)
                    continue
                }
                guard case .bool(let allowed)? = replay.value, fresh.isAllowed(bundleID: replay.key) != nil else {
                    plan.skipped.append(.init(key: replay.key, reason: "no longer in trackedApplications"))
                    kept.insert(replay.key)
                    continue
                }
                try updated.setAllowed(allowed, bundleID: replay.key)
                done.append(replay)
            }
            var noCopyKept = false
            if updated != fresh, let backups {
                do {
                    try backups.save(fresh.plist())
                } catch {
                    // No copy: switch apps back on, never off; a switch-off stays journaled for a later restore.
                    noCopyKept = true
                    Self.log.error("No copy of trackedApplications before a restore; switching apps on only: \(String(describing: error), privacy: .public)")
                    for replay in done where replay.value != .bool(true) {
                        plan.skipped.append(.init(key: replay.key, reason: "no copy of the list could be kept first, so it wasn't switched off"))
                        kept.insert(replay.key)
                    }
                    done.removeAll { $0.value != .bool(true) }
                    updated = fresh
                    for replay in done { try updated.setAllowed(true, bundleID: replay.key) }
                }
            }
            if updated != fresh {
                try beforeWrite?()
                let changes = done.compactMap { replay -> SwitchWrite? in
                    guard let previous = fresh.isAllowed(bundleID: replay.key), case .bool(let allowed)? = replay.value else { return nil }
                    return SwitchWrite(bundleID: replay.key, previous: previous, allowed: allowed)
                }
                try writeSwitches(updated, changes: changes, authorize: beforeWrite, beforeConfirm: beforeWrite)
            }
            let dropped = done.map(\.key) + plan.alreadyRestored + plan.skipped.map(\.key).filter { !kept.contains($0) }
            if !dropped.isEmpty {
                try beforeWrite?()
                try journal.update { $0.removeTracked(keys: dropped) }
            }
            return RestoreOutcome(
                replayed: done, skipped: plan.skipped, alreadyRestored: plan.alreadyRestored, noCopyKept: noCopyKept, keptInJournal: kept
            )
        }
    }
}
