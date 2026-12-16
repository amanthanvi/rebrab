import AppKit
import Foundation
import MenuBarControlCore

public enum ControlError: Error, Equatable, CustomStringConvertible {
    case grantMissing(GrantTarget, GrantState)
    case ambiguous(ItemKey, [Ambiguity])
    case notDrawn(String)
    case unconfirmed(String)
    case partial([String])

    public var description: String {
        switch self {
        case .grantMissing(let target, let state): "no usable \(target.rawValue) grant for writing (\(state)); run: grant \(target.rawValue)"
        case .ambiguous(let key, let reasons): "\(key) is ambiguous: \(reasons.map(\.description).joined(separator: "; "))"
        case .notDrawn(let what): "\(what) is not drawn on the bar"
        case .unconfirmed(let detail): "written but not confirmed on the bar: \(detail)"
        case .partial(let failures): failures.joined(separator: "; ")
        }
    }
}

/// What the controller reads MenuBarAgent's bar through: the live AX reader, or a simulation in tests.
public protocol BarReading: Sendable {
    func snapshot() throws -> MenuBarSnapshot
    func settledSnapshot(timeout: TimeInterval, interval: TimeInterval) throws -> MenuBarSnapshot
}

extension MenuBarAgentReader: BarReading {}

/// The mechanism in one place: grants, the journaled stores, and Accessibility confirmation.
public struct MenuBarController: Sendable {
    public let stateDirectory: URL
    public let grants: GrantStore
    public let journal: JournalStore
    public let table: PositionTableStore
    public let allowance: AppAllowanceStore
    public let reader: any BarReading
    public let agent: MenuBarAgentReader
    /// Tests run against in-memory preferences without bookmarks.
    public let requiresGrants: Bool
    /// Internal test hook for exercising stale-bookmark reactivation without real security-scoped bookmarks.
    var reactivateGrant: (@Sendable (GrantTarget) -> GrantState)?
    private var activateGrant: (@Sendable (GrantTarget) -> GrantState)?

    @_spi(Testing) public func withGrantSimulation(
        activate: @escaping @Sendable (GrantTarget) -> GrantState,
        reactivate: @escaping @Sendable (GrantTarget) -> GrantState
    ) -> Self {
        var copy = self
        copy.activateGrant = activate
        copy.reactivateGrant = reactivate
        return copy
    }
    public let confirmTimeout: TimeInterval
    var identityURL: URL { stateDirectory.appendingPathComponent("identity.json") }

    /// - Parameter journalURL: where the journal lives; `stateDirectory/journal.json` when nil. Builds that keep
    ///   their own grants (an app's development and release builds) share one journal, so either restores the
    ///   table as it was before any Rebrab build wrote it.
    public init(stateDirectory: URL, journalURL: URL? = nil, preferences: any PreferenceStore = ContainerPreferences(),
                home: String = NSHomeDirectory(), lock: MechanismLock = .shared, reader: (any BarReading)? = nil,
                requiresGrants: Bool = true, confirmTimeout: TimeInterval = 1.5,
                hasFullDiskAccess: (@Sendable () -> Bool)? = nil) {
        self.stateDirectory = stateDirectory
        self.grants = GrantStore(directory: stateDirectory, home: home, hasFullDiskAccess: hasFullDiskAccess)
        self.journal = JournalStore(url: journalURL ?? stateDirectory.appendingPathComponent("journal.json"), lock: lock)
        self.table = PositionTableStore(preferences: preferences, container: .menuBar(home: home), journal: journal)
        self.allowance = AppAllowanceStore(preferences: preferences, container: .controlCenter(home: home), journal: journal,
                                           backups: ControlCenterListBackups(directory: ControlCenterListBackups.directory(in: stateDirectory)))
        self.agent = MenuBarAgentReader()
        self.reader = reader ?? agent
        self.requiresGrants = requiresGrants
        self.confirmTimeout = confirmTimeout
    }

    /// Reads and writes need the user's explicit grant: a bookmark, or Full Disk Access verified by opening a file
    /// only it opens. A plist that merely opens is not consent (and the public route would read and write it anyway).
    @discardableResult
    public func requireWriteGrant(_ target: GrantTarget) throws -> GrantState {
        let state = writeGrantState(target)
        guard state.isUsableForWrites else { throw ControlError.grantMissing(target, state) }
        return state
    }

    public func writeGrantState(_ target: GrantTarget) -> GrantState {
        guard requiresGrants else { return .bookmark(refreshed: false) }
        return activateGrant?(target) ?? grants.activate(target)
    }

    /// Runs a read or write of target's container; if the container refuses this process (a long-lived
    /// process whose access lapsed: cfprefsd replaces the plist on every write, which can leave the
    /// bookmark's scope stale), re-resolves the bookmark once and tries again. A second refusal is thrown.
    public func withAccess<T>(_ target: GrantTarget, authorizeBeforeRetry: (@Sendable () throws -> Void)? = nil, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let evidence as WriteErrorEvidence {
            if case .accessDenied? = evidence.underlying as? PreferenceError,
               requiresGrants, (reactivateGrant?(target) ?? grants.reactivate(target)).isUsableForWrites
            {
                do {
                    // The retry passes the same live-trust check as a bare refusal's (#434).
                    try authorizeBeforeRetry?()
                    return try body()
                } catch let retry as WriteErrorEvidence {
                    throw WriteErrorEvidence(
                        underlying: retry.underlying,
                        planned: evidence.planned + retry.planned,
                        possiblyTouched: evidence.possiblyTouched + retry.possiblyTouched
                    )
                } catch {
                    throw WriteErrorEvidence(underlying: error, planned: evidence.planned, possiblyTouched: evidence.possiblyTouched)
                }
            }
            throw evidence
        } catch PreferenceError.accessDenied {
            guard requiresGrants, (reactivateGrant?(target) ?? grants.reactivate(target)).isUsableForWrites else {
                throw PreferenceError.accessDenied(path: target.container().plistPath)
            }
            try authorizeBeforeRetry?()
            return try body()
        }
    }

    func withAccessRetry<T>(_ target: GrantTarget, authorizeBeforeRetry: (@Sendable () throws -> Void)? = nil, _ body: () throws -> T) throws -> T {
        try withAccess(target, authorizeBeforeRetry: authorizeBeforeRetry, body)
    }

    /// The drawn bar with keys, when the table is readable; without it, owners only.
    public func resolvedBar() throws -> (MenuBarSnapshot, PositionTable?, ResolvedBar?) {
        let snapshot = try reader.settledSnapshot(timeout: 1.5, interval: 0.05)
        // Only the user's explicit grant counts as consent: a file that merely opens doesn't (ADR 0014, M2 notes).
        if requiresGrants, !grants.activate(.table).isUsableForWrites { return (snapshot, nil, nil) }
        guard let positions = try? table.read() else { return (snapshot, nil, nil) }
        let bar = ItemResolver.resolve(snapshot, table: positions)
        learn(bar)
        return (snapshot, positions, bar)
    }

    func learn(_ bar: ResolvedBar) {
        var cache = IdentityCache.load(identityURL)
        let before = cache
        cache.learn(from: bar)
        if cache != before { try? cache.save(identityURL) }
    }

    public enum MoveStatus: String, Sendable {
        case confirmed
        /// Written and in place in the read-back, but an item is not drawn; check again when it appears.
        case recheckOnReveal = "recheck on reveal"
        case alreadyInPlace = "already in place"
    }

    public struct MoveReport: Sendable {
        public var changes: [PositionChange]
        public var status: MoveStatus
        public var writeToConfirm: TimeInterval?
        /// How the order was confirmed: by MenuBarAgent's AX alone (owner, label, width), by AX matched through
        /// the table, or by rank in the read-back.
        public var confirmation: String
        /// Write rounds (a round re-plans when AX disagrees).
        public var rounds: Int
    }

    /// The AX signature of a key's drawn item: from an unambiguous resolution, else from a label learned
    /// while values matched exactly. Nil unless that signature is unique on the bar.
    public func signature(of key: ItemKey, in bar: ResolvedBar, snapshot: MenuBarSnapshot) -> String? {
        let unique = { (signature: String) in snapshot.items.filter { $0.isTableItem && $0.signature == signature }.count == 1 }
        if let resolved = bar.item(for: key), resolved.ambiguities.allSatisfy({ $0 == .overflowOrderUnknown }), unique(resolved.item.signature) {
            return resolved.item.signature
        }
        guard let label = IdentityCache.load(identityURL).label(for: key), let location = key.location else { return nil }
        let matches = snapshot.items.filter { $0.kind == .statusItem && $0.label == label && $0.locationCandidates.contains(location) }
        return matches.count == 1 ? matches[0].signature : nil
    }

    /// Puts `item` immediately `placement` `anchor` through the position table. Drawn items are confirmed by
    /// AX; when AX disagrees the write is planned again (up to 3 rounds). When either item is not drawn, the
    /// read-back rank is the confirmation and the report says to recheck on reveal. Ambiguous keys are refused.
    public func move(_ item: ItemKey, _ placement: Placement, _ anchor: ItemKey) throws -> MoveReport {
        try requireWriteGrant(.table)
        var detail = ""
        var totalChanges: [PositionChange] = []
        for round in 1...3 {
            let snapshot = try reader.settledSnapshot(timeout: 1.5, interval: 0.05)
            let before = try table.read()
            for key in [item, anchor] {
                let conflicts = ItemResolver.identityConflicts(of: key, table: before, snapshot: snapshot)
                if !conflicts.isEmpty { throw ControlError.ambiguous(key, conflicts) }
            }
            let bar = ItemResolver.resolve(snapshot, table: before)
            learn(bar)
            let present = bar.presentKeys
            let scope = present.isEmpty ? nil : present
            let itemSignature = signature(of: item, in: bar, snapshot: snapshot)
            let anchorSignature = signature(of: anchor, in: bar, snapshot: snapshot)
            let outcome = try withAccessRetry(.table) {
                try table.write(plan: { try Self.plan(item, placement, anchor, in: $0, present: scope, resend: round > 1) }, rankScope: scope)
            }
            if outcome.changes.isEmpty {
                if round == 1 { return MoveReport(changes: [], status: .alreadyInPlace, writeToConfirm: 0, confirmation: "table", rounds: round) }
                break
            }
            totalChanges += outcome.changes
            let start = Date()
            guard present.contains(item), present.contains(anchor) else {
                let checkScope = present.union([item, anchor])
                if let (left, right) = outcome.readBack.neighbours(of: item, among: checkScope),
                   placement == .before ? right == anchor : left == anchor {
                    return MoveReport(changes: totalChanges, status: .recheckOnReveal, writeToConfirm: nil,
                                      confirmation: "rank in the read-back (\(present.contains(item) ? anchor : item) is not drawn)", rounds: round)
                }
                detail = "the read-back does not place \(item) \(placement.rawValue) \(anchor)"
                continue
            }
            while Date().timeIntervalSince(start) < confirmTimeout {
                if let shot = try? reader.snapshot(), shot.isSettled {
                    let cut = shot.items.first { $0.kind == .overflowIndicator }?.frame.maxX ?? -.infinity
                    let row = shot.items.filter { $0.isTableItem && $0.frame.minX >= cut - 0.5 }.sorted { $0.frame.minX < $1.frame.minX }
                    if let itemSignature, let anchorSignature,
                       let i = row.firstIndex(where: { $0.signature == itemSignature }),
                       let a = row.firstIndex(where: { $0.signature == anchorSignature }) {
                        if placement == .before ? i + 1 == a : a + 1 == i {
                            return MoveReport(changes: totalChanges, status: .confirmed, writeToConfirm: Date().timeIntervalSince(start),
                                              confirmation: "AX alone (owner+label+width)", rounds: round)
                        }
                    } else if let now = try? table.read(), ItemResolver.resolve(shot, table: now).isPlaced(item, placement, anchor) == true {
                        return MoveReport(changes: totalChanges, status: .confirmed, writeToConfirm: Date().timeIntervalSince(start),
                                          confirmation: "AX matched through the table", rounds: round)
                    }
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            detail = "AX does not show \(item) \(placement.rawValue) \(anchor) \(confirmTimeout) s after round \(round)"
            if requiresGrants { _ = grants.reactivate(.table) }
        }
        throw ControlError.unconfirmed(detail)
    }

    /// The move's changes. On a re-sent round where the table already holds the order but the bar does not,
    /// writes the item again with another whole number in the same slot so MenuBarAgent sees a change.
    static func plan(_ item: ItemKey, _ placement: Placement, _ anchor: ItemKey, in table: PositionTable,
                     present: Set<ItemKey>?, resend: Bool) throws -> [PositionChange] {
        let changes = try PositionPlanner.move(item, placement, anchor, in: table, present: present)
        guard changes.isEmpty, resend, let value = table[item] else { return changes }
        // Neighbours among every key, drawn or not; a candidate must keep them and tie nothing.
        let slot = table.neighbours(of: item, among: nil)
        for candidate in [value.rounded(.down) + 1, value.rounded(.down) - 1] where candidate != value && candidate > table.floor {
            guard !table.raw.contains(where: { $0.key != item.rawValue && $0.value.number == candidate }) else { continue }
            let nudge = PositionChange(key: item, from: value, to: candidate)
            let after = table.applying([nudge]).neighbours(of: item, among: nil)
            if after?.left == slot?.left, after?.right == slot?.right { return [nudge] }
        }
        return changes
    }

    /// Polls MenuBarAgent until the owner's items are drawn (or gone). Returns the elapsed time, nil on timeout.
    public func waitForApp(_ bundleID: String, drawn: Bool, timeout: TimeInterval = 4) -> TimeInterval? {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if let shot = try? reader.snapshot(), shot.isSettled {
                let isDrawn = shot.items.contains { $0.kind == .statusItem && $0.bundleID == bundleID }
                if isDrawn == drawn { return Date().timeIntervalSince(start) }
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return nil
    }

    public static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    public enum RestoreScope: Sendable { case all, trackedOnly }

    public struct RestoreReport: Sendable {
        public var table: PositionTableStore.OrderRestoreOutcome?
        public var tracked: AppAllowanceStore.RestoreOutcome?
        public var restoredAppleItems: Set<AppleMenuSwitch> = []
        /// Drawn restored keys whose order AX confirmed / could not check (not drawn or no unique signature).
        public var confirmedByAX: [ItemKey] = []
        public var notChecked: [ItemKey] = []
        public var journalCleared = false
        /// The order wasn't restored because MenuBarAgent's bar couldn't be read, or listed nothing, as while macOS
        /// auto-hides the menu bar; the journal is kept. ``unreadableBarFailure`` is among the failures.
        public var barUnreadable = false
        public var failures: [String] = []

        /// The failure for an order restore refused on an unreadable bar.
        public static let unreadableBarFailure =
            "table: MenuBarAgent's bar can't be read or lists no items (as while macOS hides the menu bar), so the order wasn't restored; journal kept"

        public init() {}
    }

    /// "Restore original layout" (puts the bar back to how it was before Rebrab first changed it, undoing later
    /// moves): trackedApplications first, independent of the table; then the order table back to the snapshot
    /// (drawn entries confirmed by AX, undrawn ones by exact read-back; the journal is cleared after that). A restore with
    /// nothing left to write, as a retry after AX disagreed, confirms the snapshot's keys by AX the same way before it
    /// clears the journal. A bar read that fails or lists nothing, as while macOS auto-hides the menu bar, refuses the order part: nothing is written,
    /// the journal is kept and the report says `barUnreadable`. `.trackedOnly` is for the uninstall flag. `force`
    /// applies to trackedApplications entries changed since Rebrab wrote them. `only` limits the trackedApplications
    /// replay to those apps, and to switching them back on (AppAllowanceStore.restore).
    public func restore(scope: RestoreScope = .all, force: Bool = false, only selected: Set<String>? = nil,
                        onlyAppleItems: Set<AppleMenuSwitch>? = nil,
                        authorizeTrackedStep: (@Sendable () throws -> Void)? = nil,
                        authorizeOrderStep: (@Sendable () throws -> Void)? = nil) -> RestoreReport {
        var report = RestoreReport()
        let pending: Journal
        do { pending = try journal.load() } catch {
            report.failures.append("journal: \(error)")
            return report
        }
        let apple = Set(pending.appleHides.keys).filter { onlyAppleItems?.contains($0) ?? (selected == nil) }
        if !apple.isEmpty {
            do {
                let result = try reconcileAppleItems(hiding: [], only: apple, authorizeBeforeWrite: authorizeTrackedStep)
                report.restoredAppleItems = try apple.subtracting(journal.load().appleHides.keys)
                report.failures.append(contentsOf: result.failures)
            } catch { report.failures.append("Apple items: \(error)") }
        }
        if !pending.tracked.isEmpty, selected?.isEmpty != true {
            do {
                try authorizeTrackedStep?()
                try requireWriteGrant(.tracked)
                report.tracked = try withAccessRetry(.tracked, authorizeBeforeRetry: authorizeTrackedStep) {
                    try allowance.restore(force: force, only: selected, beforeWrite: authorizeTrackedStep)
                }
            } catch { report.failures.append("tracked: \(error)") }
        }
        guard scope == .all, !pending.table.isEmpty else { return report }
        do {
            try authorizeOrderStep?()
            try requireWriteGrant(.table)
            // A read that fails or lists nothing confirms nothing (a drawn bar always lists the Clock): write nothing
            // and keep the journal, so the restore runs again, in full, once the bar can be read. Writing here would
            // leave a second attempt with no changes, which would count as confirmed.
            guard let preSnapshot = try? reader.settledSnapshot(timeout: 1.5, interval: 0.05), !preSnapshot.items.isEmpty else {
                report.barUnreadable = true
                report.failures.append(RestoreReport.unreadableBarFailure)
                return report
            }
            let preBar = (try? table.read()).map { ItemResolver.resolve(preSnapshot, table: $0) }
            let outcome = try withAccessRetry(.table, authorizeBeforeRetry: authorizeOrderStep) {
                try table.restore(present: preBar?.presentKeys, clearJournal: false, authorizeBeforeWrite: authorizeOrderStep)
            }
            report.table = outcome
            // The journal is cleared only once AX confirms the drawn order (undrawn entries were read back
            // exactly), and only if nobody changed the journal since the restore read it. With nothing left to write,
            // as on a retry after AX disagreed, the snapshot's keys are checked against the table as it stands, so a
            // retry can't clear the journal unconfirmed (#65). Only a journal with no snapshot has nothing to check.
            let snapshotKeys = (outcome.journalRead.table.original ?? [:]).keys.map { ItemKey($0) }
            var confirmed = outcome.intended == nil && snapshotKeys.isEmpty
            if !confirmed, let intended = outcome.intended ?? (try? table.read()), let preBar {
                let keys = outcome.intended == nil ? snapshotKeys.filter { intended[$0] != nil }.sorted() : outcome.changes.map(\.key)
                let (ok, unchecked, failed) = confirmOrder(intended, keys: keys, bar: preBar, snapshot: preSnapshot)
                report.confirmedByAX = ok
                report.notChecked = unchecked
                if failed.isEmpty { confirmed = true }
                else { report.failures.append("table: AX shows a different order for \(failed.map(\.rawValue).joined(separator: ", ")); journal kept") }
            } else if !confirmed {
                report.failures.append(outcome.intended == nil
                    ? "table: nothing left to write, but the bar's items couldn't be resolved against the table to confirm the order; journal kept"
                    : "table: written, but the bar's items couldn't be resolved against the table to confirm it; journal kept")
            }
            if confirmed {
                try authorizeOrderStep?()
                report.journalCleared = try table.clearOrderJournal(ifUnchangedFrom: outcome.journalRead)
                if !report.journalCleared { report.failures.append("table: the journal changed since restore read it; not cleared") }
            }
        } catch { report.failures.append("table: \(error)") }
        return report
    }

    /// Checks, by AX signatures alone, that the visible order of `keys` among the identifiable drawn items is
    /// the intended table order. Polls until it holds or the timeout passes.
    func confirmOrder(_ intended: PositionTable, keys: [ItemKey], bar: ResolvedBar, snapshot: MenuBarSnapshot)
        -> (confirmed: [ItemKey], unchecked: [ItemKey], failed: [ItemKey]) {
        let present = bar.presentKeys
        var signatures: [ItemKey: String] = [:]
        for key in present { if let s = signature(of: key, in: bar, snapshot: snapshot) { signatures[key] = s } }
        let checked = keys.filter { signatures[$0] != nil }
        let unchecked = keys.filter { signatures[$0] == nil }
        let expected = intended.leftToRight.map(\.key).filter { signatures[$0] != nil }
        let start = Date()
        var failed = checked
        while Date().timeIntervalSince(start) < confirmTimeout {
            if let shot = try? reader.snapshot(), shot.isSettled {
                let cut = shot.items.first { $0.kind == .overflowIndicator }?.frame.maxX ?? -.infinity
                let row = shot.items.filter { $0.isTableItem && $0.frame.minX >= cut - 0.5 }.sorted { $0.frame.minX < $1.frame.minX }
                let drawnOrder = row.compactMap { item in signatures.first { $0.value == item.signature }?.key }
                let expectedVisible = expected.filter(drawnOrder.contains)
                failed = checked.filter { key in
                    guard let index = expectedVisible.firstIndex(of: key) else { return false }
                    let left = index > 0 ? expectedVisible[index - 1] : nil
                    let right = index + 1 < expectedVisible.count ? expectedVisible[index + 1] : nil
                    let at = drawnOrder.firstIndex(of: key)!
                    return (left.map { drawnOrder.firstIndex(of: $0)! > at } ?? false) || (right.map { drawnOrder.firstIndex(of: $0)! < at } ?? false)
                }
                if failed.isEmpty { break }
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return (checked.filter { !failed.contains($0) }, unchecked, failed)
    }
}

/// Standard hiding through assessment mode, kept current as apps launch: everything running is allowed except
/// the hidden apps (plus any being presented). In the app this runs in-process; the CLI runs it in a holder.
@MainActor
public final class StandardHiding {
    public let assessment = AssessmentModeController()
    public private(set) var hidden: Set<String> = []
    public private(set) var presenting: Set<String> = []
    /// When set, only these apps are allowed (assessment mode used directly), instead of "running minus hidden".
    public private(set) var explicitAllow: [String]?
    public private(set) var systemItems: [AssessmentSystemItem] = AssessmentSystemItem.allCases
    /// The running list, watched rather than launch notices: macOS posts those for no app with LSUIElement, which
    /// most menu bar apps are, so one launched while hiding was up stayed hidden by an allow list that predates it (#210).
    private var runningApplications: NSKeyValueObservation?
    /// What a change to the running list does: apply again. Tests replace it.
    var reapply: @MainActor (StandardHiding) -> Void = { hiding in Task { @MainActor in try? await hiding.apply() } }
    private var lastAllow: [String] = []

    public init() {}

    public var isNeeded: Bool { explicitAllow != nil || !hidden.isEmpty }

    public func configure(hidden: Set<String>, presenting: Set<String>, explicitAllow: [String]?, systemItems: [AssessmentSystemItem]) async throws {
        self.hidden = hidden
        self.presenting = presenting
        self.explicitAllow = explicitAllow
        self.systemItems = systemItems
        try await apply(force: true)
    }

    public func allowList() -> [String] {
        var allow = Set(explicitAllow ?? NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if explicitAllow == nil { allow.subtract(hidden) }
        allow.formUnion(presenting)
        return allow.sorted()
    }

    public func apply(force: Bool = false) async throws {
        guard isNeeded else {
            assessment.invalidate()
            lastAllow = []
            return
        }
        let allow = allowList()
        if !force, allow == lastAllow, assessment.isActive { return }
        do {
            try await assessment.activate(allowedBundleIDs: allow, systemItems: systemItems)
            lastAllow = allow
        } catch AssessmentError.superseded {
            // A newer apply is in flight and will install the current allow-list.
        }
    }

    /// Re-applies when the running list changes, so new apps are not hidden by an allow-list that predates them.
    ///
    /// Lifecycle: the observation lives until ``stop()`` or until this is released. A change can arrive on any thread;
    /// it is handed to the main actor before anything is read.
    public func observeLaunches() {
        guard runningApplications == nil else { return }
        runningApplications = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.runningApplicationsChanged() }
        }
    }

    public var isObservingLaunches: Bool { runningApplications != nil }

    /// An app started or quit.
    func runningApplicationsChanged() {
        reapply(self)
    }

    public func stop() {
        runningApplications?.invalidate()
        runningApplications = nil
        assessment.invalidate()
    }
}
