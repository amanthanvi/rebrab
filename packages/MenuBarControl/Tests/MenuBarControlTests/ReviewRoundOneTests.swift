import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// Repro scenarios from council round 1 on PR #3, against the in-memory store (no live system writes).
@Suite struct ReviewRoundOneTests {
    let container = PreferenceContainer.menuBar(home: "/nonexistent")
    let A = ItemKey("status:com.example.a::A"), B = ItemKey("status:com.example.b::B")
    let C = ItemKey("status:com.example.c::C"), D = ItemKey("status:com.example.d::D")
    let E = ItemKey("status:com.example.e::E"), F = ItemKey("status:com.example.f::F")

    func table(_ values: [ItemKey: Double]) -> [String: PlistValue] {
        var raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(151)]
        for (key, value) in values { raw[key.rawValue] = .real(value) }
        return raw
    }

    func makeStore(_ raw: [String: PlistValue]) -> (InMemoryPreferences, PositionTableStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-review-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(raw)]])
        let store = PositionTableStore(preferences: preferences, container: container,
                                       journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock))
        return (preferences, store, directory)
    }

    func external(_ preferences: InMemoryPreferences, _ changes: [ItemKey: Double]) {
        var raw = preferences.externalRead(PositionTable.preferenceKey, in: container)?.dictionaryValue ?? [:]
        for (key, value) in changes { raw[key.rawValue] = .real(value) }
        preferences.externalWrite(.dictionary(raw), forKey: PositionTable.preferenceKey, in: container)
    }

    func order(_ store: PositionTableStore, _ keys: [ItemKey]) throws -> [ItemKey] {
        try store.read().leftToRight.map(\.key).filter(keys.contains)
    }

    /// Blocker 1 (R1): after MenuBarAgent normalizes, restore still returns the original order (now: the snapshot).
    @Test func restoreAfterNormalizationRestoresTheOriginalOrder() throws {
        let original = table([A: 200, B: 260, C: 320, D: 380])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(D, .after, A, in: $0) })
        #expect(try order(store, [A, B, C, D]) == [C, B, A, D])
        external(preferences, [D: 211, A: 271, B: 331, C: 391])  // a ⌘-drag elsewhere normalizes every drawn item
        let outcome = try store.restore()
        #expect(outcome.restored == [A, B, C, D].sorted())
        #expect(try store.read().raw == original)
        #expect(try store.journal.load().isEmpty)
    }

    /// Should 4: no whole number between two neighbours; respace the neighbour range in the same attempt.
    @Test func noRoomRespacesTheNeighbours() throws {
        let (_, store, directory) = makeStore(table([A: 300, B: 301, C: 250]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let outcome = try store.write(plan: { try PositionPlanner.move(C, .before, A, in: $0) })
        #expect(try order(store, [A, B, C]) == [B, C, A])
        let after = try store.read()
        #expect(outcome.changes.allSatisfy { $0.isWritable && $0.to! > after.floor })
        #expect(Set(outcome.changes.map(\.key)).isSubset(of: [B, C]))
    }

    /// Round 3 rule: restore puts back the snapshot, so a user's later drag of a Rebrab-touched item is undone too.
    @Test func restoreUndoesALaterDragOfATouchedItem() throws {
        let original = table([A: 200, B: 260, C: 320, D: 380, E: 440])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(A, .before, C, in: $0) })
        external(preferences, [A: 500])  // the user drags A to the far left
        try store.write(plan: { try PositionPlanner.move(B, .before, E, in: $0) })
        _ = try store.restore()
        #expect(try store.read().raw == original)
        #expect(try store.journal.load().isEmpty)
    }

    /// Should 6 (R1): an entry already back at its original value needs no write; a restore always completes
    /// and clears the journal, so nothing can block later commands.
    @Test func journalIsIdempotent() throws {
        let original = table([A: 200, B: 260, C: 320])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(A, .before, B, in: $0) })
        external(preferences, [A: 200])  // someone put it back already
        let writes = preferences.writeCount
        let first = try store.restore()
        #expect(first.changes.isEmpty)
        #expect(preferences.writeCount == writes)
        #expect(try store.journal.load().isEmpty)

        try store.write(plan: { try PositionPlanner.move(A, .before, C, in: $0) })
        external(preferences, [A: 240])  // the user moved it since
        #expect(try store.restore().restored == [A])
        #expect(try store.read().raw == original)
        #expect(try store.journal.load().isEmpty)
        #expect(try store.restore().changes.isEmpty)
    }

    /// Should 7: a baseline replay that would change a drawn key's rank is refused.
    @Test func baselineRestoreNeverReordersDrawnItems() throws {
        let (_, store, directory) = makeStore(table([Y: 700, F: 640, X: 600]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let baseline = PositionTable(raw: table([Y: 400, X: 300]))
        let drawn: Set<ItemKey> = [X, Y, F, .clock, ItemKey("module:BentoBox-0")]
        _ = try store.restore(toBaseline: baseline, present: drawn)
        #expect(try order(store, [X, Y, F]) == [Y, F, X])
    }

    /// Round 2: a ⌘-drag normalizes untouched drawn entries so they cross an absent key in rank; plain restore
    /// puts them back from the journal's own snapshot (no external backup).
    @Test func plainRestoreRepairsUntouchedEntriesFromTheJournalSnapshot() throws {
        let T = ItemKey("status:com.example.t::T"), U1 = ItemKey("status:com.example.u1::U1"), U2 = ItemKey("status:com.example.u2::U2")
        let absent = ItemKey("status:com.example.absent::X")
        let original = table([T: 500, absent: 420, U2: 360, U1: 300])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(T, .after, U1, in: $0) })  // T to the trailing end
        external(preferences, [T: 180, U1: 380, U2: 440])  // a drag normalizes: U2 now ranks left of the absent X
        let outcome = try store.restore(present: [T, U1, U2, .clock, ItemKey("module:BentoBox-0")])
        #expect(try store.read().raw == original)
        #expect(Set(outcome.restored) == [T, U1, U2])
        #expect(try store.journal.load().isEmpty)
    }

    var X: ItemKey { ItemKey("status:com.example.x::X") }
    var Y: ItemKey { ItemKey("status:com.example.y::Y") }
}
