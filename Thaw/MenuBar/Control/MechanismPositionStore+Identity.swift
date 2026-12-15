//
//  MechanismPositionStore+Identity.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// Which table key an item is stored under (ADR 0014, Inventory and identity).
/// An ambiguous match is never written: a second item with one title, an
/// Item-N key when the app has several, or a location two processes share.
extension MechanismPositionStore {
    // MARK: Identity

    /// MenuBarAgent's own bar, read through Accessibility, cached briefly so a
    /// pass that resolves several items reads it once. An edit pins one read for
    /// its whole plan (beginEdit). The time is taken before the read.
    func barSnapshot() -> MenuBarSnapshot? {
        if let pinned = unnamed.pinned { return pinned }
        if let snapshotCache, snapshotCache.at.duration(to: .now) < .milliseconds(400) {
            return snapshotCache.snapshot
        }
        let start = ContinuousClock.now
        lastReadWasEmpty = false
        guard mechanism.isLiveSystemAllowed, let snapshot = try? mechanism.control.reader.snapshot() else { return nil }
        // A read that lists nothing, as an auto-hidden bar's does (a drawn bar always lists the Clock), is no read: every
        // item would place as hidden. It isn't kept (HiddenBarGate).
        lastReadWasEmpty = snapshot.items.isEmpty
        guard !lastReadWasEmpty else { return nil }
        snapshotCache = (start, snapshot, .now)
        return snapshot
    }

    /// Where a whole batch of items is on the bar, and the bar window's frame, from one bar read and one table read: the
    /// snapshot is kept for the whole classification (`unnamed.pinned`), so no key resolution takes a second one (a later read
    /// could be of another bar), and the table is read once for all of it. Nil when the bar or the table can't be read; a read
    /// that lists nothing is no read (barSnapshot).
    func barRead(of items: [MenuBarItem]) -> BarRead? {
        guard let table = readTable(), !table.raw.isEmpty, let snapshot = barSnapshot() else { return nil }
        return withPinnedSnapshot(snapshot) {
            BarRead(places: barPlaces(among: items, in: table, peers: items), barFrame: snapshot.barFrame)
        }
    }

    /// Starts one write's plan: one fresh bar read for all of it (a read cached by a trace or an earlier plan
    /// would repeat that plan's refusals), and no pairing records from earlier edits. False when the bar can't
    /// be read: an edit then writes nothing.
    func beginEdit() -> Bool {
        unnamed.paired = [:]
        unnamed.settling = []
        unnamed.lockedBar = nil
        unnamed.pinned = nil
        unnamed.pinnedAt = nil
        invalidateSnapshot()
        let snapshot = barSnapshot()
        unnamed.pinned = snapshot
        unnamed.pinnedAt = snapshot == nil ? nil : (snapshotCache?.at ?? ContinuousClock.now)
        return unnamed.pinned != nil
    }

    /// Ends the plan begun by beginEdit.
    func endEdit() {
        unnamed.pinned = nil
        unnamed.pinnedAt = nil
        unnamed.lockedBar = nil
    }

    /// Runs one edit's plan and write (attempt) on a fresh bar read, and nothing without one. It never waits: when
    /// one of targets refused only because its app's order hasn't stood for UnnamedItems.settle (and only that: a
    /// pairing that fails under the lock refuses the whole edit, with no retry), it keeps the deadline for the async
    /// caller (SettledEdit), which sleeps, walks the bar again and runs the edit once more as the retry
    /// (SettleRetryScope). Layout then hears of the retry's refusals, or of this attempt's when there is no retry.
    func editing<T>(targets: [MenuBarItem], failed: T, attempt: () -> T) -> T {
        let isRetry = SettleRetryScope.isRetry
        // Nothing from an earlier edit carries over: its deadline is its own, and its refusals were told by its
        // caller (endRetry) or on the next turn.
        unnamed.settleDeadline = nil
        let earlier = unnamed.pendingRefusals
        unnamed.pendingRefusals = []
        // Decided once, for the whole edit: with the main display's bar auto-hidden, or a bar read that lists nothing, no
        // item can be placed for certain (HiddenBarGate). An explicit edit is told why, once.
        let hidden = HiddenBarGate.isBarDrawn(mechanism) == false
        guard !hidden, beginEdit() else {
            endEdit()
            if hidden || lastReadWasEmpty {
                if ExplicitLayoutEdit.isActive { postHiddenBarRefusal() }
            } else if isRetry {
                // A retry that can't read the bar still says why the first attempt refused.
                earlier.forEach(postRefusal)
            }
            return failed
        }
        unnamed.deferred = []
        let result = attempt()
        let mayWait = !isRetry && ExplicitLayoutEdit.isActive && mechanism.canWriteTable && PositionWriteHold.current?.isValid == true
        let deadline = mayWait ? settleDeadline(for: targets) : nil
        endEdit()
        let refusals = unnamed.deferred ?? []
        unnamed.deferred = nil
        guard let deadline else {
            refusals.forEach(postRefusal)
            return result
        }
        let waitMs = max(0, Int((ContinuousClock.now.duration(to: deadline) / .milliseconds(1)).rounded()))
        diagLog.debug("an app's order hasn't stood yet; the caller can plan again in \(waitMs) ms")
        unnamed.settleDeadline = deadline
        unnamed.pendingRefusals = refusals
        // A caller that doesn't retry never takes the deadline: its refusals are told on the next turn.
        Task { @MainActor [weak self] in self?.flushUntakenRefusals() }
        return result
    }

    /// The deadline the last edit left, once: the caller sleeps until it, walks the bar again and runs the edit
    /// once more as the retry, then calls endRetry.
    func takeSettleDeadline() -> ContinuousClock.Instant? {
        defer { unnamed.settleDeadline = nil }
        return unnamed.settleDeadline
    }

    /// Ends a retry the caller took a deadline for: tells Layout of the first attempt's refusals if the retry never
    /// ran (cancelled, or the bar couldn't be walked), and forgets them.
    func endRetry() {
        let refusals = unnamed.pendingRefusals
        unnamed.pendingRefusals = []
        refusals.forEach(postRefusal)
    }

    /// Tells Layout of refusals kept for a retry no caller took.
    func flushUntakenRefusals() {
        guard unnamed.settleDeadline != nil else { return }
        unnamed.settleDeadline = nil
        endRetry()
    }

    /// Whether an edit of items must pair from a list walked just before it: one of them is paired by its place on
    /// the bar (pairsByPosition) at a location with more than one key, where a cached list could show its items
    /// where they were before MenuBarAgent swapped them. A location with one key has one pairing.
    func needsFreshWalk(for items: [MenuBarItem]) -> Bool {
        guard let table = readTable() else { return false }
        return items.contains { item in
            Self.pairsByPosition(item, in: table) && Self.locationCandidates(for: item).contains { location in
                table.statusKeyCount(at: location) > 1
            }
        }
    }

    /// Whether resolve pairs item by its place on the bar rather than by name: an app's own status item, the first of
    /// its title, whose title names no key at its location other than Item-N ones (an unnamed key, or a title that
    /// isn't its key's name), at a location the table has keys for.
    static func pairsByPosition(_ item: MenuBarItem, in table: PositionTable) -> Bool {
        guard item.tag.namespace != .menuBarAgent, item.tag.instanceIndex == 0 else { return false }
        let locations = locationCandidates(for: item)
        let present = locations.map { ItemKey.status(location: $0, name: item.tag.title) }.filter { table[$0] != nil }
        guard present.allSatisfy(\.isPositionallyNamed) else { return false }
        return locations.contains { table.hasStatusKey(at: $0) }
    }

    /// When the apps of targets that refused as settling in this edit's own pairing (unnamedKey) will have stood for
    /// UnnamedItems.settle; nil when none did. An app the edit didn't pair isn't waited for.
    func settleDeadline(for targets: [MenuBarItem]) -> ContinuousClock.Instant? {
        guard let mappings = unnamed.cache?.mappings else { return nil }
        let ends = targets.compactMap { item -> ContinuousClock.Instant? in
            guard let location = Self.locationCandidates(for: item).first(where: { mappings[$0] != nil }),
                  unnamed.settling.contains(location), let mapping = mappings[location],
                  mapping.refusal == .settling, let since = mapping.observation?.since
            else { return nil }
            return since + UnnamedItems.settle
        }
        return ends.max()
    }

    /// Forgets the cached bar, after a write changed it.
    func invalidateSnapshot() {
        snapshotCache = nil
        overflowRead.epoch += 1
        // The table is about to change: the shared read outdates too.
        BarObservation.shared.invalidate()
    }

    /// The key item is stored under, or nil when it cannot be told for certain.
    ///
    /// - Parameter peers: the items listed with it; a sibling with the same
    ///   title makes both ambiguous, whichever instance this is.
    ///   - forWriting: a key to write must pass the identity checks against
    ///     MenuBarAgent's bar, so without a bar read there is none. A read (the
    ///     protocol's resolveKey) falls back to the name alone.
    func resolve(_ item: MenuBarItem, in table: PositionTable, peers: [MenuBarItem] = [], forWriting: Bool = true) -> ItemKey? {
        resolve(item, in: table, peers: peers, forWriting: forWriting, snapshot: barSnapshot())
    }

    /// resolve(_:in:peers:forWriting:) against the bar read in hand, never reading the bar again (the overflow listing).
    func resolve(
        _ item: MenuBarItem, in table: PositionTable, peers: [MenuBarItem] = [], forWriting: Bool = true, snapshot: MenuBarSnapshot?, bar: ResolvedBar? = nil
    ) -> ItemKey? {
        if forWriting, snapshot == nil { return nil }
        if item.tag.namespace == .menuBarAgent {
            return snapshot.flatMap { resolveSystemItem(item, in: table, snapshot: $0, bar: bar) }
        }
        // A namesake the edit's walk doesn't list is a stale cached one, unless it may still exist (namesakeMayRemain).
        let hasNamesake = peers.contains {
            $0.tag.namespace == item.tag.namespace && $0.tag.title == item.tag.title && $0.tag.instanceIndex != item.tag.instanceIndex
                && (!WalkedScope.isUnlisted($0) || Self.namesakeMayRemain($0, of: item, snapshot: snapshot))
        }
        guard !hasNamesake else { return nil }
        let locations = Self.locationCandidates(for: item)
        let candidates = locations.map { ItemKey.status(location: $0, name: item.tag.title) }
        let present = candidates.filter { table[$0] != nil }
        // A second item with the same title has no key of its own.
        guard item.tag.instanceIndex == 0 else { return nil }
        // An app's unnamed items are known by their AX titles, not their Item-N keys: paired by rank on the bar
        // when that is certain (unnamedKey), and then by that pairing alone. Thaw's own Item-N titles follow the
        // app's tree, not MenuBarAgent's order, so a title that reads as a key names it only under M1's rule: the
        // app has one Item-N key, or draws one item (identityConflicts below, which also refuses a shared location).
        // For an item the edit's walk lists, the rule holds as in M1; at worst it writes a key the app no longer draws,
        // which moves nothing. An unlisted item's title is the cache's (WalkedScope): it never pairs by position, and
        // names its key only where that name can't be a sibling's (unlistedNameHolds).
        if present.allSatisfy(\.isPositionallyNamed), let snapshot,
           let mapped = unnamedKey(of: item, at: locations, snapshot: snapshot, table: table) {
            if let key = mapped.key { return key }
            guard namesItsKey(item, present: present, snapshot: snapshot, table: table) else { return nil }
        }
        guard present.count == 1, let key = present.first else {
            if present.count > 1 {
                diagLog.debug("item matches \(present.count) keys; ambiguous")
            }
            return nil
        }
        if let snapshot, !ItemResolver.identityConflicts(of: key, table: table, snapshot: snapshot).isEmpty {
            diagLog.debug("key is ambiguous; not written")
            return nil
        }
        return key
    }

    // MARK: Unnamed items

    /// The Item-N key item is drawn under, from its app's mapping on this read, or the refusal when its app
    /// has Item-N keys and no certain mapping; nil when its app has none, or item isn't drawn.
    func unnamedKey(of item: MenuBarItem, at locations: [String], snapshot: MenuBarSnapshot, table: PositionTable)
        -> (key: ItemKey?, refusal: UnnamedItems.Refusal?)? {
        guard let (location, mapping) = resolvedUnnamedMapping(at: locations, snapshot: snapshot, table: table) else { return nil }
        // An item the edit's walk doesn't list isn't drawn: its cached frame can sit on a sibling's child. Its app
        // drawing others means it changed its items since the cache saw it; one in the overflow says so.
        if WalkedScope.isUnlisted(item) {
            let refusal: UnnamedItems.Refusal = mapping.refusal == .inOverflow ? .inOverflow : mapping.drawnCount > 0 ? .renumbered : .notDrawn
            return (nil, refusal)
        }
        if mapping.refusal == .settling, unnamed.pinned != nil { unnamed.settling.insert(location) }
        let entries = snapshot.items.filter { $0.kind == .statusItem && Self.isDrawnEntry($0, of: item) }
        guard entries.count == 1, let entry = entries.first else {
            return (nil, mapping.refusal ?? .orderMismatch)
        }
        guard let key = mapping.keys[entry.childIndex] else { return (nil, mapping.refusal ?? .orderMismatch) }
        if unnamed.pinned != nil {
            let bundleID = item.tag.namespace.bundleIdentifier
            let liveApp = mapping.ownerPID.flatMap(Self.lookupRunningApp(pid:))
            // Only capture a display label when the live PID's bundle matches the item's own bundle ID;
            // unbundled helpers keep location/generic fallback so PID reuse never leaks another app's name.
            let verifiedName: String? = if let bundleID, liveApp?.bundleID == bundleID {
                liveApp?.localizedName
            } else {
                nil
            }
            unnamed.paired[key] = UnnamedPairing.Stamp(
                location: location,
                mapping: mapping,
                itemIdentifier: item.uniqueIdentifier,
                ownerBundleID: bundleID,
                ownerDisplayName: verifiedName
            )
        }
        return (key, nil)
    }

    /// Whether item, which its app's mapping didn't pair, names its one present key by its title: an item the edit's
    /// walk lists under M1's rule, one it doesn't only where the name can't be a sibling's (unlistedNameHolds).
    private func namesItsKey(_ item: MenuBarItem, present: [ItemKey], snapshot: MenuBarSnapshot, table: PositionTable) -> Bool {
        guard present.count == 1, let key = present.first, let location = key.location else { return false }
        if WalkedScope.isUnlisted(item) { return unlistedNameHolds(key, of: item, in: table, snapshot: snapshot) }
        return !ItemResolver.positionalIsAmbiguous(location: location, table: table, drawnCount: Self.drawnCount(at: location, in: snapshot))
    }

    /// Whether a namesake the edit's walk doesn't list may still exist, so it keeps item ambiguous: its cached place is
    /// item's (what a renumbered walk looks like), or this bar read doesn't draw exactly as many items for the two
    /// processes (the namesake's cached one, and item's, which differ after a relaunch) as the walk lists for their app.
    /// More means a twin may be in the overflow, which an app's own walk often leaves out; fewer (an empty read while
    /// the bar is auto-hidden, say) means the read can't vouch for either. The rule frees only an item the walk lists:
    /// for one it doesn't (a concealed app's, whose twin the walk doesn't list either), the namesake may. Without a bar
    /// read, it may.
    static func namesakeMayRemain(_ namesake: MenuBarItem, of item: MenuBarItem, snapshot: MenuBarSnapshot?) -> Bool {
        guard let snapshot, let listed = WalkedScope.listed, !WalkedScope.isUnlisted(item) else { return true }
        if isSamePlace(namesake.bounds, item.bounds) { return true }
        let pids: Set<Int32> = [namesake.sourcePID ?? namesake.ownerPID, item.sourcePID ?? item.ownerPID]
        return snapshot.items.count { $0.kind == .statusItem && pids.contains($0.ownerPID) } != listed.count(of: namesake.tag.namespace)
    }

    /// Whether an item the edit's walk doesn't list may still be known by its name, key, because that name can't be a
    /// sibling's: its location has exactly one Item-N key (M1's one-key rule: a concealed or parked single-item app),
    /// or this bar read lists it in macOS's overflow under that key (OverflowedItems), as an anchor an order keeps.
    func unlistedNameHolds(_ key: ItemKey, of item: MenuBarItem, in table: PositionTable, snapshot: MenuBarSnapshot) -> Bool {
        guard let location = key.location else { return false }
        if table.positionalKeyCount(at: location) == 1 { return true }
        let pid = item.sourcePID ?? item.ownerPID
        return OverflowedItems.listed(snapshot: snapshot, table: table).contains { $0.key == key && $0.ownerPID == pid }
    }

    /// Whether entry is item's drawn child: of its process, and the same place (isSamePlace).
    nonisolated static func isDrawnEntry(_ entry: DrawnItem, of item: MenuBarItem) -> Bool {
        entry.ownerPID == (item.sourcePID ?? item.ownerPID) && isSamePlace(entry.frame, item.bounds)
    }

    /// Whether two frames are one item's (UnnamedItems.isSamePlace).
    nonisolated static func isSamePlace(_ first: CGRect, _ second: CGRect) -> Bool {
        UnnamedItems.isSamePlace(first, second)
    }

    /// How many items are drawn at location.
    nonisolated static func drawnCount(at location: String, in snapshot: MenuBarSnapshot) -> Int {
        snapshot.items.filter { $0.kind == .statusItem && $0.locationCandidates.contains(location) }.count
    }

    /// Every app's unnamed-item mapping on this bar and table read, worked out once per read and decided at the
    /// time it is worked out, after both reads. An app whose process or number of items changed since the
    /// previous read refuses as renumbered (UnnamedItems).
    /// Only an edit (beginEdit) records what it saw: a read-only resolve (a trace, a check whether an order is
    /// stored, Layout's listing) a moment before an edit would otherwise use up the edit's renumbering and swap checks.
    func unnamedMappings(snapshot: MenuBarSnapshot, table: PositionTable) -> [String: UnnamedItems.Mapping] {
        let records = unnamed.pinned != nil
        // One answer per bar read and table in an edit; each decided at the time it is made (the later of the read and now).
        let readAt = snapshotCache.flatMap { $0.snapshot == snapshot ? $0.at : nil } ?? unnamed.pinnedAt ?? .now
        if records, let cache = unnamed.cache, cache.readAt == readAt, cache.snapshot == snapshot, cache.table == table {
            return cache.mappings
        }
        let mappings = UnnamedItems.mappings(snapshot: snapshot, table: table, previous: unnamed.observations, now: .now)
        guard records else { return mappings }
        for (location, mapping) in mappings {
            unnamed.observations[location] = mapping.observation
            if let refusal = mapping.refusal, mapping.drawnCount > 0 {
                diagLog.debug("unnamed keys not paired with drawn items: \(Self.unnamedRefusalLogToken(refusal))")
            }
        }
        unnamed.cache = (readAt, snapshot, table, mappings)
        return mappings
    }

    // MARK: Keys proven to name no icon

    func isProvenAbsent(_ key: String) -> Bool {
        absence.isSettled(key)
    }

    func recordAbsenceEvidence(seen: Set<String>, blank: Set<String>) -> Set<String> {
        absence.record(seen: seen, blank: blank)
    }

    func resetAbsenceEvidence() {
        absence = AbsenceLedger()
    }

    private func resolveSystemItem(_ item: MenuBarItem, in table: PositionTable, snapshot: MenuBarSnapshot, bar: ResolvedBar? = nil) -> ItemKey? {
        if item.tag.title == "com.apple.menuextra.clock" { return .clock }
        let bar = bar ?? ItemResolver.resolve(snapshot, table: table)
        let matches = bar.items.filter { $0.item.kind == .systemItem && $0.item.identifier == item.tag.title }
        guard matches.count == 1, let resolved = matches.first, resolved.isUnambiguous else { return nil }
        return resolved.key
    }

    /// Where MenuBarAgent may key the item: the bundle identifier when the app
    /// runs from /Applications, else the executable name; both are offered.
    /// This process's own items are keyed only under its own location (the one
    /// OrderWriteOrigin writes): a key another build left under the same name
    /// at the other location is not theirs.
    static func locationCandidates(for item: MenuBarItem) -> [String] {
        let pid = item.sourcePID ?? (item.ownerPID > 0 ? item.ownerPID : nil)
        if pid == ProcessInfo.processInfo.processIdentifier {
            return OrderWriteOrigin.ownLocation.map { [$0] } ?? []
        }
        let bundleID = item.tag.namespace.bundleIdentifier
        let app = pid.flatMap(NSRunningApplication.init(processIdentifier:))
            ?? bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
        if let app {
            return ItemLocation.candidates(
                bundleID: app.bundleIdentifier ?? bundleID,
                bundlePath: app.bundleURL?.path,
                executableName: app.executableURL?.lastPathComponent
            )
        }
        // Not running: the installed copy says where it would run from.
        let installed = bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        let executable = installed.flatMap { Bundle(url: $0)?.executableURL?.lastPathComponent }
        return ItemLocation.candidates(bundleID: bundleID, bundlePath: installed?.path, executableName: executable)
    }
}
