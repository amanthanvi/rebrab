import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// Council round 3 on PR #3: "restore original layout" puts the order table back to the snapshot, whatever
/// happened since (MenuBarAgent normalization or a user's drag), and clears the journal.
@Suite struct ReviewRoundThreeTests {
    let container = PreferenceContainer.menuBar(home: "/nonexistent")
    func key(_ name: String) -> ItemKey { ItemKey("status:com.example.\(name.lowercased())::\(name)") }

    func table(_ values: [String: Double]) -> [String: PlistValue] {
        var raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(151)]
        for (name, value) in values { raw[key(name).rawValue] = .real(value) }
        return raw
    }

    func makeStore(_ raw: [String: PlistValue], directory: URL? = nil) -> (InMemoryPreferences, PositionTableStore, URL) {
        let directory = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("mbc-review3-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(raw)]])
        let store = PositionTableStore(preferences: preferences, container: container,
                                       journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock))
        return (preferences, store, directory)
    }

    func external(_ preferences: InMemoryPreferences, _ changes: [String: Double?]) {
        var raw = preferences.externalRead(PositionTable.preferenceKey, in: container)?.dictionaryValue ?? [:]
        for (name, value) in changes { raw[key(name).rawValue] = value.map(PlistValue.real) }
        preferences.externalWrite(.dictionary(raw), forKey: PositionTable.preferenceKey, in: container)
    }

    func drawn(_ names: [String]) -> Set<ItemKey> { Set(names.map(key)).union([.clock, ItemKey("module:BentoBox-0")]) }

    /// B1: the touched key is not drawn, and its neighbour slides onto its stale value.
    @Test func b1UndrawnTouchedKeyIsRestored() throws {
        let original = table(["K": 241, "B": 211, "M": 181])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = drawn(["K", "B", "M"])
        try store.write(plan: { try PositionPlanner.move(key("K"), .after, key("B"), in: $0, present: bar) }, rankScope: bar)
        let k = try store.read()[key("K")]!
        external(preferences, ["B": k])  // K's app is hidden; a layout moves B onto K's stale value
        _ = try store.restore(present: drawn(["B", "M"]))
        #expect(try store.read().raw == original)
        #expect(try store.journal.load().isEmpty)
    }

    /// B2: a value the restore writes would tie an undrawn key's stale value.
    @Test func b2NoTieWithAStaleValue() throws {
        let original = table(["A": 300, "S": 260, "B": 230, "C": 200])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = drawn(["A", "B", "C"])  // S is not drawn
        try store.write(plan: { try PositionPlanner.move(key("C"), .before, key("A"), in: $0, present: bar) }, rankScope: bar)
        external(preferences, ["C": 290, "A": 260, "B": 230])  // a drag normalizes; A lands on S's stale 260
        _ = try store.restore(present: bar)
        #expect(try store.read().raw == original)
        #expect(try store.journal.load().isEmpty)
    }

    /// Muse 2: several adjacent keys that appeared after the snapshot, moved in one write, are placed back in
    /// their order after their snapshot predecessor, deterministically across fresh journal loads.
    @Test func muse2AdjacentLateKeysAreDeterministic() throws {
        for _ in 0..<25 {
            let (preferences, store, directory) = makeStore(table(["A": 400, "C": 200, "Z": 380]))
            defer { try? FileManager.default.removeItem(at: directory) }
            try store.write(plan: { try PositionPlanner.move(key("Z"), .after, key("C"), in: $0) })  // takes the snapshot
            external(preferences, ["X1": 360, "X2": 330, "X3": 300])  // three new items between Z's old place and C
            try store.write(plan: { table in
                [("X1", 170.0), ("X2", 165.0), ("X3", 160.0)].map { PositionChange(key: key($0.0), from: table[key($0.0)], to: $0.1) }
            })
            // A fresh process loads the journal from disk.
            let (_, reloaded, _) = makeStore([:], directory: directory)
            let restorer = PositionTableStore(preferences: preferences, container: container, journal: reloaded.journal)
            _ = try restorer.restore()
            let order = try restorer.read().leftToRight.map(\.key).filter { ["A", "Z", "X1", "X2", "X3", "C"].map(key).contains($0) }
            // Z had been moved away when X1-X3 appeared, so their nearest snapshot predecessor is A.
            #expect(order == ["A", "X1", "X2", "X3", "Z", "C"].map(key))
            #expect(try restorer.journal.load().isEmpty)
        }
    }

    /// A ⌘-drag of a Rebrab-touched item, then restore: the snapshot comes back, the drag is undone.
    @Test func dragThenRestoreReturnsTheSnapshot() throws {
        let original = table(["A": 281, "B": 251, "X": 211, "C": 181, "S": 230])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = drawn(["A", "B", "X", "C"])
        try store.write(plan: { try PositionPlanner.move(key("X"), .before, key("A"), in: $0, present: bar) }, rankScope: bar)
        external(preferences, ["X": 271, "A": 241, "B": 211, "C": 181])  // layout
        external(preferences, ["A": 281, "X": 241, "B": 211, "C": 181])  // the user drags X between A and B
        _ = try store.restore(present: bar)
        #expect(try store.read().raw == original)
        #expect(try store.journal.load().isEmpty)
        // forget works after restore: nothing is kept in the journal.
        #expect(try store.forget([key("S")], present: bar).map(\.key) == [key("S")])
    }

    /// A restore either completes and clears the journal, or fails before writing and changes nothing.
    @Test func failedRestoreChangesNothing() throws {
        let (preferences, store, directory) = makeStore(table(["A": 300, "B": 260]))
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(key("A"), .after, key("B"), in: $0) })
        let journal = try store.journal.load()
        let refused: [String: PlistValue] = [key("A").rawValue: .real(1)]  // a refused read: no module:Clock
        preferences.externalWrite(.dictionary(refused), forKey: PositionTable.preferenceKey, in: container)
        let writes = preferences.writeCount
        #expect(throws: WriteError.self) { try store.restore() }
        #expect(preferences.writeCount == writes)
        #expect(try store.journal.load() == journal)
        #expect(preferences.externalRead(PositionTable.preferenceKey, in: container) == .dictionary(refused))
    }
}
