import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// The tracked-switch journal states (docs/MENUBAR_CONTROL_BOUNDARY.md) at the store's own interface: each caller's
/// branch of the write-ahead discipline, against a store that refuses as the live adapter does.
@Suite(.serialized) struct TrackedSwitchStateTests {
    let container = PreferenceContainer.controlCenter(home: "/nonexistent")
    let a = "com.example.a"
    let b = "com.example.b"

    func list(_ allowed: [String: Bool]) -> TrackedApplications {
        TrackedApplications(pairs: allowed.sorted { $0.key < $1.key }.map { bundleID, isAllowed in
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]), value: .dictionary(["isAllowed": .bool(isAllowed)]))
        })
    }

    func make(_ allowed: [String: Bool]) throws -> (MenuBarController, GatedPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-switch-states-\(UUID().uuidString)")
        let base = InMemoryPreferences([container: [TrackedApplications.preferenceKey: try list(allowed).plist()]])
        let preferences = GatedPreferences(base: base, container: container)
        let controller = MenuBarController(stateDirectory: directory, preferences: preferences, home: "/nonexistent", lock: testLock,
                                           requiresGrants: false)
        return (controller, preferences, directory)
    }

    func value(_ bundleID: String, in preferences: GatedPreferences) throws -> Bool? {
        try TrackedApplications(plist: preferences.base.externalRead(TrackedApplications.preferenceKey, in: container)).isAllowed(bundleID: bundleID)
    }

    // MARK: Refusal before effect

    @Test func aRefusalAtTheAccessCheckRestoresThePriorEntryWithoutAReadBack() throws {
        let (controller, preferences, directory) = try make([a: true, b: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: b)
        let before = try controller.journal.load()
        preferences.refuseAccessCheck = true
        #expect(throws: PreferenceError.self) { _ = try controller.allowance.setAllowed(false, bundleID: a) }
        #expect(preferences.readsRefused, "the refusal took reads with it, as the live adapter's does")
        #expect(try controller.journal.load() == before)
        #expect(try value(a, in: preferences) == true)
    }

    @Test func aRefusalFromTheWriteItselfKeepsTheIntentWhenNothingCanBeRead() throws {
        let (controller, preferences, directory) = try make([a: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        preferences.refuseWriteCall = true
        #expect(throws: PreferenceError.self) { _ = try controller.allowance.setAllowed(false, bundleID: a) }
        let intent = try #require(controller.journal.load().tracked[a]?.unconfirmedWrite)
        #expect(intent.previous == .bool(true) && intent.written == .bool(false))
    }

    @Test func theBookmarkRetryOwnsBothSidesOfAnUndeterminedIntent() throws {
        let (_, preferences, directory) = try make([a: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        var controller = MenuBarController(stateDirectory: directory, preferences: preferences, home: "/nonexistent", lock: testLock,
                                           requiresGrants: true)
        let journal = controller.journal
        let bundleID = a
        let heldAtReactivation = FlagBox()
        controller.reactivateGrant = { _ in
            heldAtReactivation.set(journal.peek()?.tracked[bundleID]?.unconfirmedWrite?.written == .bool(false))
            preferences.restoreAccess()
            return .bookmark(refreshed: true)
        }
        preferences.refuseWriteCall = true
        let outcome = try controller.withAccess(.tracked) {
            try controller.allowance.setAllowed(false, bundleID: a, respectingExternalChanges: true)
        }
        #expect(heldAtReactivation.get(), "the refused write's effect was unknown, so its intent stayed")
        #expect(outcome.changed && preferences.writes == 1)
        #expect(try value(a, in: preferences) == false)
        let entry = try #require(controller.journal.load().tracked[a])
        #expect(entry.unconfirmedWrite == nil && entry.lastWritten == .bool(false) && entry.original == .bool(true))
    }

    // MARK: Write requested and resolved

    @Test func theOriginalSurvivesARepeatedAttemptBeforeConfirmation() throws {
        let (controller, preferences, directory) = try make([a: true, b: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        preferences.omitFromReadBack = [a]
        #expect(throws: WriteError.self) { _ = try controller.allowance.setAllowed(false, bundleID: a) }
        #expect(try value(a, in: preferences) == false, "the write landed; only its read-back was missing")
        preferences.omitFromReadBack = []
        _ = try controller.allowance.setAllowed(true, bundleID: a, respectingExternalChanges: true)
        #expect(try controller.journal.load().tracked[a] == nil, "back at the original from before the first attempt")
    }

    @Test func anOrdinaryShowBackToTheOriginalResolvesAtOnce() throws {
        let (controller, _, directory) = try make([a: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: a)
        #expect(try controller.journal.load().tracked[a]?.lastWritten == .bool(false))
        _ = try controller.allowance.setAllowed(true, bundleID: a, respectingExternalChanges: true)
        #expect(try controller.journal.load().tracked[a] == nil)
    }

    // MARK: Confirmed, at the no-op read

    @Test func aRevocationAtTheNoOpReadLeavesTheJournalAsItWas() throws {
        let (controller, preferences, directory) = try make([a: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        try controller.journal.update {
            $0.beginTrackedWrite(bundleID: a, previous: true, intended: false)
            $0.verifyTrackedValue(bundleID: a, value: false, resolve: false)
            $0.beginTrackedWrite(bundleID: a, previous: false, intended: true)
        }
        let before = try controller.journal.load()
        let revoked = FlagBox()
        preferences.base.afterRead = { _, _ in revoked.set(true) }
        #expect(throws: WriteError.unauthorized("revoked at the read")) {
            _ = try controller.allowance.setAllowed(true, bundleID: a, respectingExternalChanges: true, authorizeBeforeWrite: {
                if revoked.get() { throw WriteError.unauthorized("revoked at the read") }
            })
        }
        #expect(try controller.journal.load() == before)
        #expect(preferences.writes == 0)
    }

    // MARK: Batch restore

    @Test func aPartialBatchReadBackConfirmsTheSwitchesItShows() throws {
        let (controller, preferences, directory) = try make([a: true, b: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: a)
        _ = try controller.allowance.setAllowed(false, bundleID: b)
        preferences.omitFromReadBack = [b]
        #expect(throws: WriteError.notApplied(key: b, expected: .bool(true), found: nil)) { _ = try controller.allowance.restore() }
        preferences.omitFromReadBack = []
        #expect(try controller.journal.load().tracked[a] == nil, "A's restore was read back, so it's confirmed and resolved")
        #expect(try controller.journal.load().tracked[b]?.unconfirmedWrite?.written == .bool(true))

        // The person switches A off in System Settings: that's theirs now, and the next restore leaves it.
        var changed = try TrackedApplications(plist: preferences.base.externalRead(TrackedApplications.preferenceKey, in: container))
        try changed.setAllowed(false, bundleID: a)
        preferences.base.externalWrite(try changed.plist(), forKey: TrackedApplications.preferenceKey, in: container)
        _ = try controller.allowance.restore()
        #expect(try value(a, in: preferences) == false && value(b, in: preferences) == true)
        #expect(try controller.journal.load().tracked.isEmpty)
    }

    @Test func aBatchRestoreRefusesAnEmptyRead() throws {
        let (controller, preferences, directory) = try make([a: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: a)
        let before = try controller.journal.load()
        preferences.base.externalWrite(nil, forKey: TrackedApplications.preferenceKey, in: container)
        #expect(throws: WriteError.implausibleTrackedList) { _ = try controller.allowance.restore() }
        #expect(try controller.journal.load() == before)
    }

    @Test func aBatchRestoreReportsAndDropsAnExternalValueUnlessForced() throws {
        let (controller, preferences, directory) = try make([a: false])
        defer { try? FileManager.default.removeItem(at: directory) }
        // A superseded replay put A back on and kept the entry; the person then switched A off in System Settings.
        let keptAtOriginal = { (journal: inout Journal) in
            journal.beginTrackedWrite(bundleID: self.a, previous: true, intended: false)
            journal.verifyTrackedValue(bundleID: self.a, value: false, resolve: false)
            journal.beginTrackedWrite(bundleID: self.a, previous: false, intended: true)
            journal.verifyTrackedValue(bundleID: self.a, value: true, resolve: false)
        }
        try controller.journal.update(keptAtOriginal)
        let outcome = try controller.allowance.restore()
        #expect(outcome.replayed.isEmpty && outcome.skipped.map(\.key) == [a] && outcome.keptInJournal.isEmpty)
        #expect(preferences.writes == 0)
        #expect(try value(a, in: preferences) == false, "the person's change stays")
        #expect(try controller.journal.load().tracked[a] == nil)

        // Forced, the restore puts the original back over the change.
        try controller.journal.update(keptAtOriginal)
        let forced = try controller.allowance.restore(force: true)
        #expect(forced.replayed.map(\.key) == [a] && forced.skipped.isEmpty)
        #expect(try value(a, in: preferences) == true)
        #expect(try controller.journal.load().tracked[a] == nil)
    }

    // MARK: Temporary reveal

    @Test func aTemporaryRevealKeepsItsRecoveryEntry() throws {
        let (controller, _, directory) = try make([a: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: a)
        _ = try controller.allowance.setAllowed(true, bundleID: a, temporary: true)
        let journal = try controller.journal.load()
        #expect(journal.perAppRevealedByPresent == [a] && journal.perAppRevealUnconfirmed.isEmpty)
        #expect(journal.perAppHidden == [a])
    }

    @Test func anUnconfirmedTemporaryRevealIsListedAsUncertain() throws {
        let (controller, preferences, directory) = try make([a: true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: a)
        preferences.omitFromReadBack = [a]
        #expect(throws: WriteError.self) { _ = try controller.allowance.setAllowed(true, bundleID: a, temporary: true) }
        let journal = try controller.journal.load()
        #expect(journal.perAppRevealedByPresent == [a] && journal.perAppRevealUnconfirmed == [a])
        #expect(journal.perAppHidden == [a])
    }

    // MARK: Journal format

    @Test func aSavedJournalIsInThisBuildsFormat() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-switch-states-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock)
        var older = Journal()
        older.version = 4
        older.recordTrackedWrite(bundleID: a, previous: true, written: false)
        try store.save(older)
        #expect(try store.load().version == Journal.currentVersion && Journal.currentVersion == 5)
    }
}

/// The live adapter's refusals over an in-memory list. Its access check refuses before anything is set; a refusal
/// from the write call itself comes after that check passed. Either takes reads with it until access returns.
final class GatedPreferences: PreferenceStore, @unchecked Sendable {
    let base: InMemoryPreferences
    let container: PreferenceContainer
    private let lock = NSLock()
    private var state = (refuseAccessCheck: false, refuseWriteCall: false, readsRefused: false, omit: Set<String>(), omitAfter: 0, writes: 0)

    init(base: InMemoryPreferences, container: PreferenceContainer) {
        self.base = base
        self.container = container
    }

    var refuseAccessCheck: Bool {
        get { lock.withLock { state.refuseAccessCheck } }
        set { lock.withLock { state.refuseAccessCheck = newValue } }
    }

    var refuseWriteCall: Bool {
        get { lock.withLock { state.refuseWriteCall } }
        set { lock.withLock { state.refuseWriteCall = newValue } }
    }

    /// Bundle IDs left out of every read after the next write, as a list read back without them.
    var omitFromReadBack: Set<String> {
        get { lock.withLock { state.omit } }
        set {
            lock.withLock {
                state.omit = newValue
                state.omitAfter = state.writes
            }
        }
    }

    var readsRefused: Bool { lock.withLock { state.readsRefused } }
    var writes: Int { lock.withLock { state.writes } }

    func restoreAccess() {
        lock.withLock {
            state.refuseAccessCheck = false
            state.refuseWriteCall = false
            state.readsRefused = false
        }
    }

    private func deny() -> PreferenceError {
        lock.withLock { state.readsRefused = true }
        return PreferenceError.accessDenied(path: "/nonexistent/gated-fixture")
    }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        let (refused, omit, readBack) = lock.withLock { (state.readsRefused, state.omit, state.writes > state.omitAfter) }
        if refused { throw PreferenceError.accessDenied(path: "/nonexistent/gated-fixture") }
        let value = try base.read(key, in: container)
        guard readBack, !omit.isEmpty, key == TrackedApplications.preferenceKey else { return value }
        var shown = try TrackedApplications(plist: value)
        shown.pairs.removeAll { $0.bundleID.map(omit.contains) == true }
        return try shown.plist()
    }

    func requireWriteAccess(in container: PreferenceContainer) throws {
        if refuseAccessCheck { throw deny() }
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        if refuseAccessCheck || refuseWriteCall { throw deny() }
        try base.write(value, forKey: key, in: container)
        lock.withLock { state.writes += 1 }
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func get() -> Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}
