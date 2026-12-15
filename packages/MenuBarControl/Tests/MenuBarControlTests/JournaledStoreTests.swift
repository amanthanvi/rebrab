import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// The write rules, against an in-memory preference store (no live system writes).
@Suite struct JournaledStoreTests {
    let container = PreferenceContainer.menuBar(home: "/nonexistent")
    let tracked = PreferenceContainer.controlCenter(home: "/nonexistent")
    let a = ItemKey("status:com.example.a::A")
    let b = ItemKey("status:com.example.b::B")

    var baseTable: [String: PlistValue] {
        ["module:Clock": .real(0), "module:BentoBox-0": .real(151), "status:com.example.a::A": .real(200),
         "status:com.example.b::B": .real(260), "status:com.example.c::C": .real(320), "status:other::int": .integer(400)]
    }

    func makeStores(_ table: [String: PlistValue]? = nil) -> (InMemoryPreferences, PositionTableStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-test-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(table ?? baseTable)]])
        let store = PositionTableStore(preferences: preferences, container: container, journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock))
        return (preferences, store, directory)
    }

    @Test func writesOnlyPlannedEntriesAndJournalsFirst() throws {
        let (preferences, store, directory) = makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let outcome = try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) })
        #expect(outcome.changes == [PositionChange(key: a, from: 200, to: 290)])
        let after = try store.read()
        for (key, value) in baseTable where key != a.rawValue { #expect(after.raw[key] == value) }
        #expect(after.raw["status:other::int"] == .integer(400))
        #expect(after.raw[a.rawValue] == .real(290))
        #expect(preferences.writeCount == 1)
        let journal = try store.journal.load()
        #expect(journal.table.original == baseTable)
        #expect(journal.table.touched.keys.sorted() == [a.rawValue])
        #expect(journal.table.touched[a.rawValue]?.writes.last?.written == .real(290))
        #expect(journal.table.touched[a.rawValue]?.writes.first?.writer == BuildIdentity.current)
    }

    @Test("An invoked preference write keeps its fresh preimages when the call or its read-back fails", arguments: [false, true])
    func preservesEvidenceFromInvokedWrites(throwsFromWrite: Bool) throws {
        let (preferences, original, directory) = makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reads = Counter()
        let container = container
        let firstKey = a.rawValue
        preferences.afterRead = { prefs, _ in
            if reads.increment() == 1 {
                var values = prefs.externalRead(PositionTable.preferenceKey, in: container)?.dictionaryValue ?? [:]
                values[firstKey] = .real(220)
                prefs.externalWrite(.dictionary(values), forKey: PositionTable.preferenceKey, in: container)
            }
        }
        let store = PositionTableStore(
            preferences: FailedConfirmation(store: preferences, throwsFromWrite: throwsFromWrite),
            container: container,
            journal: original.journal
        )
        do {
            _ = try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) })
            Issue.record("A refused invocation must report its attempted changes")
        } catch let error as WriteErrorEvidence {
            let final = [PositionChange(key: a, from: 220, to: 290)]
            #expect(error.planned == final)
            #expect(error.possiblyTouched == final)
            #expect(error.underlying is PreferenceError || error.underlying is WriteError)
        }
    }

    private struct FailedConfirmation: PreferenceStore {
        let store: InMemoryPreferences
        let throwsFromWrite: Bool

        func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
            try store.read(key, in: container)
        }

        func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
            if throwsFromWrite {
                try store.write(value, forKey: key, in: container)
                throw PreferenceError.accessDenied(path: container.plistPath)
            }
        }
    }

    @Test func retriesWhenSomethingElseChangedRankBeforeTheWrite() throws {
        let (preferences, store, directory) = makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reads = Counter()
        preferences.afterRead = { prefs, _ in
            // Another process moves C to the far left right after the first (planning) read.
            if reads.increment() == 1 {
                var table = prefs.externalRead(PositionTable.preferenceKey, in: PreferenceContainer.menuBar(home: "/nonexistent"))?.dictionaryValue ?? [:]
                table["status:com.example.c::C"] = .real(900)
                prefs.externalWrite(.dictionary(table), forKey: PositionTable.preferenceKey, in: PreferenceContainer.menuBar(home: "/nonexistent"))
            }
        }
        let outcome = try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) })
        #expect(outcome.attempts == 2)
        #expect(try store.read().raw["status:com.example.c::C"] == .real(900))
        #expect(preferences.writeCount == 1)
    }

    @Test func normalizationWithoutRankChangeDoesNotRetryButReplans() throws {
        let (preferences, store, directory) = makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reads = Counter()
        preferences.afterRead = { prefs, _ in
            // MenuBarAgent normalizes values (same order) between the two reads.
            if reads.increment() == 1 {
                var table = prefs.externalRead(PositionTable.preferenceKey, in: PreferenceContainer.menuBar(home: "/nonexistent"))?.dictionaryValue ?? [:]
                table["status:com.example.b::B"] = .real(270)
                table["status:com.example.c::C"] = .real(330)
                prefs.externalWrite(.dictionary(table), forKey: PositionTable.preferenceKey, in: PreferenceContainer.menuBar(home: "/nonexistent"))
            }
        }
        let outcome = try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) })
        #expect(outcome.attempts == 1)
        #expect(outcome.changes == [PositionChange(key: a, from: 200, to: 300)])
    }

    @Test func givesUpWhenRanksKeepChanging() throws {
        let (preferences, store, directory) = makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reads = Counter()
        preferences.afterRead = { prefs, _ in
            // Every read, another process swaps C between the far left and the slot between A and B.
            let n = reads.increment()
            var table = prefs.externalRead(PositionTable.preferenceKey, in: PreferenceContainer.menuBar(home: "/nonexistent"))?.dictionaryValue ?? [:]
            table["status:com.example.c::C"] = .real(n % 2 == 1 ? 1000 : 230)
            prefs.externalWrite(.dictionary(table), forKey: PositionTable.preferenceKey, in: PreferenceContainer.menuBar(home: "/nonexistent"))
        }
        #expect(throws: WriteError.self) { try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) }) }
        #expect(preferences.writeCount == 0)
        #expect(try store.journal.load().isEmpty)
    }

    @Test func refusesUnwritableValues() throws {
        let (preferences, store, directory) = makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        for bad in [151.0, 100, 290.5, -1] {
            #expect(throws: WriteError.self) { try store.write(plan: { _ in [PositionChange(key: a, from: 200, to: bad)] }) }
        }
        #expect(throws: WriteError.self) { try store.write(plan: { _ in [PositionChange(key: .clock, from: 0, to: 300)] }) }
        #expect(preferences.writeCount == 0)
    }

    @Test func restorePutsBackTheSnapshotAndClearsTheJournal() throws {
        let (preferences, store, directory) = makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let c = ItemKey("status:com.example.c::C")
        try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) })
        try store.write(plan: { try PositionPlanner.move(b, .before, c, in: $0) })
        // MenuBarAgent normalizes, then someone else moves B to the far left.
        var table = try store.read().raw
        table[a.rawValue] = .real(205)
        table[c.rawValue] = .real(299)
        table[b.rawValue] = .real(999)
        preferences.externalWrite(.dictionary(table), forKey: PositionTable.preferenceKey, in: container)

        let outcome = try store.restore()
        #expect(outcome.restored == [a, b, c].sorted())
        #expect(try store.read().raw == baseTable)  // integer entries keep their type
        #expect(try store.journal.load().isEmpty)
    }

    @Test func neverWritesOnTopOfAnEmptyOrForeignRead() throws {
        let (preferences, store, directory) = makeStores(["status:com.example.a::A": .real(200), "status:com.example.b::B": .real(260)])
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: WriteError.implausibleTable(entries: 2)) { try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) }) }
        try store.journal.update { $0.recordTableWrite(before: PositionTable(raw: baseTable), changes: [PositionChange(key: a, from: 200, to: 290)]) }
        #expect(throws: WriteError.implausibleTable(entries: 2)) { try store.restore() }
        #expect(preferences.writeCount == 0)
    }

    @Test func baselineRestoreUndoesNormalizationOnlyWhereRanksHold() throws {
        // MenuBarAgent shifted B and C by +130 (normalization, same order); D is not on the bar.
        var now = baseTable
        now[b.rawValue] = .real(390)
        now["status:com.example.c::C"] = .real(450)
        now["status:com.example.d::D"] = .real(999)
        var saved = baseTable
        saved["status:com.example.d::D"] = .real(500)
        let (preferences, store, directory) = makeStores(now)
        defer { try? FileManager.default.removeItem(at: directory) }
        let present: Set<ItemKey> = [a, b, ItemKey("status:com.example.c::C"), .clock, ItemKey("module:BentoBox-0")]
        let outcome = try store.restore(toBaseline: PositionTable(raw: saved), present: present)
        #expect(outcome.replayed.map(\.key) == [b.rawValue, "status:com.example.c::C"])
        #expect(outcome.skipped == [.init(key: "status:com.example.d::D", reason: "not on the bar")])
        #expect(try store.read().raw[b.rawValue] == .real(260))
        #expect(preferences.writeCount == 1)

        // Moved since: C now sits right of A, so its neighbours differ and it is left alone.
        var moved = baseTable
        moved["status:com.example.c::C"] = .real(190)
        let (_, other, otherDirectory) = makeStores(moved)
        defer { try? FileManager.default.removeItem(at: otherDirectory) }
        let skipped = try other.restore(toBaseline: PositionTable(raw: baseTable), present: present)
        #expect(skipped.replayed.isEmpty && skipped.skipped.map(\.key) == ["status:com.example.c::C"])
    }

    @Test func forgetRefusesPresentAndJournaledEntries() throws {
        let (_, store, directory) = makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: WriteError.self) { try store.forget([a], present: [a]) }
        try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) })
        #expect(throws: WriteError.self) { try store.forget([a], present: []) }
        let removed = try store.forget([ItemKey("status:com.example.c::C")], present: [])
        #expect(removed.map(\.key) == [ItemKey("status:com.example.c::C")])
        #expect(try store.read().raw["status:com.example.c::C"] == nil)
    }

    @Test func allowanceStoreJournalsAndRestores() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let list = TrackedApplications(pairs: [
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]), value: .dictionary(["isAllowed": .bool(true), "x": .integer(1)])),
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.b")])]), value: .dictionary(["isAllowed": .bool(false)])),
        ])
        let preferences = InMemoryPreferences([tracked: [TrackedApplications.preferenceKey: try list.plist()]])
        let store = AppAllowanceStore(preferences: preferences, container: tracked, journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock))
        let hidden = try store.setAllowed(false, bundleID: "com.example.a")
        #expect(hidden.changed && hidden.previous)
        #expect(try store.read().isAllowed(bundleID: "com.example.a") == false)
        #expect(try store.read().pairs[1] == list.pairs[1])
        #expect(try store.setAllowed(false, bundleID: "com.example.a").changed == false)
        #expect(throws: TrackedApplications.CodecError.self) { try store.setAllowed(false, bundleID: "com.example.none") }
        #expect(throws: WriteError.self) { try store.forget(bundleID: "com.example.b", isRunning: true) }
        #expect(throws: WriteError.self) { try store.forget(bundleID: "com.example.a", isRunning: false) }
        let outcome = try store.restore()
        #expect(outcome.replayed.map(\.key) == ["com.example.a"])
        #expect(try store.read() == list)
        #expect(try store.forget(bundleID: "com.example.b", isRunning: false) == 1)
        #expect(try store.read().pairs.count == 1)
    }

    @Test func grantStoreRejectsTheWrongFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = GrantStore(directory: directory, home: "/nonexistent", hasFullDiskAccess: { false })
        #expect(throws: GrantError.self) { try store.store(pickedURL: URL(fileURLWithPath: "/etc/hosts"), for: .table) }
        #expect(store.activate(.table) == .missing)
        #expect(try store.revoke(.table) == false)
    }

    @Test("AppAllowanceStore.restore calls beforeWrite independently before preferences.write and before journal.update")
    func allowanceRestoreCallsBeforeWriteAtBothWriteBoundaries() throws {
        struct BoundaryAbort: Error {}

        // 1. Abort on first beforeWrite (immediately before preferences.write): 0 preference writes, journal untouched.
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-bw1-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let prefs = InMemoryPreferences()
            let container = PreferenceContainer.controlCenter(home: "/nonexistent")
            let tracked = try TrackedApplications(pairs: [
                TrackedApplications.Pair(
                    key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]),
                    value: .dictionary(["isAllowed": .bool(false)])
                ),
            ]).plist()
            try prefs.write(tracked, forKey: TrackedApplications.preferenceKey, in: container)
            let journal = JournalStore(url: directory.appendingPathComponent("journal.json"), lock: MechanismLock.at(directory.appendingPathComponent("m.lock")))
            try journal.update { $0.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false, temporary: false) }
            let store = AppAllowanceStore(preferences: prefs, container: container, journal: journal)
            let writesBefore = prefs.writeCount

            #expect(throws: BoundaryAbort.self) {
                _ = try store.restore(beforeWrite: { throw BoundaryAbort() })
            }
            #expect(prefs.writeCount == writesBefore)
            #expect(try journal.load().tracked["com.example.a"] != nil)
        }

        // 2. Allow planning and the write boundary (preferences.write runs), abort on the third check (before the journal records
        // the read-back): preference is restored, journal entry stays intact.
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-bw2-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let prefs = InMemoryPreferences()
            let container = PreferenceContainer.controlCenter(home: "/nonexistent")
            let tracked = try TrackedApplications(pairs: [
                TrackedApplications.Pair(
                    key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.b")])]),
                    value: .dictionary(["isAllowed": .bool(false)])
                ),
            ]).plist()
            try prefs.write(tracked, forKey: TrackedApplications.preferenceKey, in: container)
            let journal = JournalStore(url: directory.appendingPathComponent("journal.json"), lock: MechanismLock.at(directory.appendingPathComponent("m.lock")))
            try journal.update { $0.recordTrackedWrite(bundleID: "com.example.b", previous: true, written: false, temporary: false) }
            let store = AppAllowanceStore(preferences: prefs, container: container, journal: journal)
            let calls = Counter()

            #expect(throws: BoundaryAbort.self) {
                _ = try store.restore(beforeWrite: {
                    if calls.increment() == 3 { throw BoundaryAbort() }
                })
            }
            #expect(try journal.load().tracked["com.example.b"] != nil)
        }
    }

    @Test("AppAllowanceStore.restore checks beforeWrite before dropping entries already at their original value")
    func allowanceRestoreChecksBeforeWriteBeforeDroppingRestoredEntries() throws {
        struct BoundaryAbort: Error {}
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-bw3-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences()
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        // com.example.c is already back on, so the restore writes no preference and only drops its journal entry.
        let tracked = try TrackedApplications(pairs: [
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.c")])]),
                value: .dictionary(["isAllowed": .bool(true)])
            ),
        ]).plist()
        try prefs.write(tracked, forKey: TrackedApplications.preferenceKey, in: container)
        let journal = JournalStore(url: directory.appendingPathComponent("journal.json"), lock: MechanismLock.at(directory.appendingPathComponent("m.lock")))
        try journal.update { $0.recordTrackedWrite(bundleID: "com.example.c", previous: true, written: false, temporary: false) }
        let store = AppAllowanceStore(preferences: prefs, container: container, journal: journal)
        let writesBefore = prefs.writeCount

        #expect(throws: BoundaryAbort.self) {
            _ = try store.restore(beforeWrite: { throw BoundaryAbort() })
        }
        #expect(prefs.writeCount == writesBefore)
        #expect(try journal.load().tracked["com.example.c"] != nil, "a refused boundary keeps the entry for a later restore")

        let outcome = try store.restore()
        #expect(outcome.alreadyRestored == ["com.example.c"])
        #expect(try journal.load().tracked["com.example.c"] == nil)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int { lock.withLock { value += 1; return value } }
}
