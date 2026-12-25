import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// Repro scenarios from council round 1 on PR #3, against the in-memory store (no live system writes).
@Suite struct ReviewRoundOneTests: PositionTableSuite {
    let A = ItemKey("status:com.example.a::A"), B = ItemKey("status:com.example.b::B")
    let C = ItemKey("status:com.example.c::C")
    let F = ItemKey("status:com.example.f::F")

    func table(_ values: [ItemKey: Double]) -> [String: PlistValue] {
        var raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(151)]
        for (key, value) in values { raw[key.rawValue] = .real(value) }
        return raw
    }

    func external(_ preferences: InMemoryPreferences, _ changes: [ItemKey: Double]) {
        var raw = preferences.externalRead(PositionTable.preferenceKey, in: container)?.dictionaryValue ?? [:]
        for (key, value) in changes { raw[key.rawValue] = .real(value) }
        preferences.externalWrite(.dictionary(raw), forKey: PositionTable.preferenceKey, in: container)
    }

    func order(_ store: PositionTableStore, _ keys: [ItemKey]) throws -> [ItemKey] {
        try store.read().leftToRight.map(\.key).filter(keys.contains)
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

    var X: ItemKey { ItemKey("status:com.example.x::X") }
    var Y: ItemKey { ItemKey("status:com.example.y::Y") }
}
