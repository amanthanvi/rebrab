import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// Repro scenarios from council round 2 on PR #3 (restore and journal semantics), in memory.
@Suite struct ReviewRoundTwoTests: PositionTableSuite {
    // MARK: A. Stale (not drawn) keys must not make Rebrab's own entries unrestorable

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

    @Test func dRespaceKeepsHiddenItemsInOrder() throws {
        let table = PositionTable(raw: table(["B": 301, "A": 300, "H": 315, "C": 250], cc: 100))
        let changes = try PositionPlanner.move(key("C"), .before, key("A"), in: table, present: drawn(["A", "B", "C"]))
        let after = table.applying(changes)
        let names = ["H", "B", "C", "A"].map(key)
        #expect(after.leftToRight.map(\.key).filter(names.contains) == names)
        #expect(changes.allSatisfy { $0.isWritable && $0.to! > after.floor })
    }
}
