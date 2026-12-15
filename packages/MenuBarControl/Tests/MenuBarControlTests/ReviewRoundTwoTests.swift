import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// Repro scenarios from council round 2 on PR #3 (restore and journal semantics), in memory.
@Suite struct ReviewRoundTwoTests {
    let container = PreferenceContainer.menuBar(home: "/nonexistent")
    let clock = ItemKey.clock, cc = ItemKey("module:BentoBox-0")
    func key(_ name: String) -> ItemKey { ItemKey("status:com.example.\(name.lowercased())::\(name)") }

    func table(_ values: [String: Double], cc ccValue: Double = 151) -> [String: PlistValue] {
        var raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(ccValue)]
        for (name, value) in values { raw[key(name).rawValue] = .real(value) }
        return raw
    }

    func makeStore(_ raw: [String: PlistValue]) -> (InMemoryPreferences, PositionTableStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-review2-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(raw)]])
        let store = PositionTableStore(preferences: preferences, container: container,
                                       journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock))
        return (preferences, store, directory)
    }

    /// Sets (or, with nil, removes) entries as MenuBarAgent or the user would.
    func external(_ preferences: InMemoryPreferences, _ changes: [String: Double?]) {
        var raw = preferences.externalRead(PositionTable.preferenceKey, in: container)?.dictionaryValue ?? [:]
        for (name, value) in changes { raw[key(name).rawValue] = value.map(PlistValue.real) }
        preferences.externalWrite(.dictionary(raw), forKey: PositionTable.preferenceKey, in: container)
    }

    func order(_ store: PositionTableStore, _ names: [String]) throws -> [String] {
        let keys = names.map(key)
        return try store.read().leftToRight.map(\.key).filter(keys.contains).map { $0.location!.replacingOccurrences(of: "com.example.", with: "").uppercased() }
    }

    func drawn(_ names: [String]) -> Set<ItemKey> { Set(names.map(key)).union([clock, cc]) }

    // MARK: A. Stale (not drawn) keys must not make Rebrab's own entries unrestorable

    /// A1: a stale key recorded as the neighbour; a layout puts the moved key's value below it.
    @Test func a1StaleNeighbourCrossedByLayout() throws {
        let (preferences, store, directory) = makeStore(table(["K": 280, "B": 260, "A": 200, "S": 222]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = drawn(["K", "B", "A"])
        try store.write(plan: { try PositionPlanner.move(key("K"), .after, key("B"), in: $0, present: bar) }, rankScope: bar)
        #expect(try store.read()[key("K")] == 241)  // between B (260) and the stale S (222): every key counts
        external(preferences, ["K": 220, "B": 240])
        _ = try store.restore(present: bar)
        #expect(try order(store, ["K", "B", "A", "S"]) == ["K", "B", "S", "A"])
        #expect(try store.read().raw == table(["K": 280, "B": 260, "A": 200, "S": 222]))
        #expect(try store.journal.load().isEmpty)
    }

    /// A2: the recorded neighbour's app quits, and the moved key takes its stale value.
    @Test func a2NeighbourQuitAndValueTie() throws {
        let (preferences, store, directory) = makeStore(table(["K": 241, "B": 211, "M": 181]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = drawn(["K", "B", "M"])
        try store.write(plan: { try PositionPlanner.move(key("K"), .after, key("B"), in: $0, present: bar) }, rankScope: bar)
        external(preferences, ["K": 211, "B": 241])  // layout
        external(preferences, ["K": 181])            // M's app quits; K moves into its place, tying M's stale 181
        _ = try store.restore(present: drawn(["K", "B"]))
        #expect(try store.read().raw == table(["K": 241, "B": 211, "M": 181]))
        #expect(try store.journal.load().isEmpty)
    }

    /// A3: a recorded neighbour is forgotten (removed from the table).
    @Test func a3RecordedNeighbourForgotten() throws {
        let (preferences, store, directory) = makeStore(table(["K": 300, "B": 260, "S": 230, "A": 200]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = drawn(["K", "B", "S", "A"])
        try store.write(plan: { try PositionPlanner.move(key("K"), .after, key("B"), in: $0, present: bar) }, rankScope: bar)
        external(preferences, ["S": nil, "K": 230])  // S's app is gone and its entry forgotten
        _ = try store.restore(present: drawn(["K", "B", "A"]))
        #expect(try store.read().raw == table(["K": 300, "B": 260, "A": 200]))  // S stays forgotten
    }

    // MARK: B. Keys first seen after the snapshot

    @Test func bKeyFirstSeenAfterTheSnapshotIsRestored() throws {
        let (preferences, store, directory) = makeStore(table(["Z": 400, "C": 320, "A": 200]))
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(key("Z"), .after, key("A"), in: $0) })  // takes the snapshot
        external(preferences, ["X": 260])  // a new item appears between C and A
        try store.write(plan: { try PositionPlanner.move(key("X"), .after, key("Z"), in: $0) })  // X to the trailing end
        let outcome = try store.restore()
        #expect(try order(store, ["Z", "C", "X", "A"]) == ["Z", "C", "X", "A"])
        #expect(outcome.restored == [key("Z")] && outcome.placed == [key("X")])
        #expect(try store.journal.load().isEmpty)
    }

    // MARK: C. The untouched repair must not undo a user's drag

    /// Widths A/B/C 30, X 40. Original A B X C; Rebrab moves X before A; the user drags X between A and B.
    /// Round 3: restore returns the snapshot (the drag of a Rebrab-touched item is undone).
    @Test func cRestoreReturnsTheSnapshotAfterAUsersDrag() throws {
        let original = table(["A": 281, "B": 251, "X": 211, "C": 181])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = drawn(["A", "B", "X", "C"])
        try store.write(plan: { try PositionPlanner.move(key("X"), .before, key("A"), in: $0, present: bar) }, rankScope: bar)
        external(preferences, ["X": 271, "A": 241, "B": 211, "C": 181])  // layout
        external(preferences, ["A": 281, "X": 241, "B": 211, "C": 181])  // the user drags X between A and B
        _ = try store.restore(present: bar)
        #expect(try store.read().raw == original)
        #expect(try store.journal.load().isEmpty)
    }

    /// Equal widths: values tie on the way back; restoring the exact snapshot must not fail the read-back.
    @Test func cEqualValuesDoNotFailTheRestore() throws {
        let original = table(["A": 271, "B": 241, "X": 211, "C": 181])
        let (preferences, store, directory) = makeStore(original)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = drawn(["A", "B", "X", "C"])
        try store.write(plan: { try PositionPlanner.move(key("X"), .before, key("A"), in: $0, present: bar) }, rankScope: bar)
        external(preferences, ["X": 271, "A": 241, "B": 211, "C": 181])
        external(preferences, ["A": 271, "X": 241, "B": 211, "C": 181])
        _ = try store.restore(present: bar)
        #expect(try store.read().raw == original)
    }

    @Test func dRespaceKeepsHiddenItemsInOrder() throws {
        let table = PositionTable(raw: table(["B": 301, "A": 300, "H": 315, "C": 250], cc: 100))
        let changes = try PositionPlanner.move(key("C"), .before, key("A"), in: table, present: drawn(["A", "B", "C"]))
        let after = table.applying(changes)
        let names = ["H", "B", "C", "A"].map(key)
        #expect(after.leftToRight.map(\.key).filter(names.contains) == names)
        #expect(changes.allSatisfy { $0.isWritable && $0.to! > after.floor })
    }
}
