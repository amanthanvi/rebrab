import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// Council round 4 on PR #3.
@Suite struct ReviewRoundFourTests {
    let container = PreferenceContainer.menuBar(home: "/nonexistent")
    func key(_ name: String) -> ItemKey { ItemKey("status:com.example.\(name.lowercased())::\(name)") }

    func table(_ values: [String: Double], cc: Double = 151, extra: [String: PlistValue] = [:]) -> [String: PlistValue] {
        var raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(cc)]
        for (name, value) in values { raw[key(name).rawValue] = .real(value) }
        return raw.merging(extra) { $1 }
    }

    func makeStore(_ raw: [String: PlistValue]) -> (InMemoryPreferences, PositionTableStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-review4-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(raw)]])
        let store = PositionTableStore(preferences: preferences, container: container,
                                       journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock))
        return (preferences, store, directory)
    }

    func set(_ preferences: InMemoryPreferences, _ raw: [String: PlistValue]) {
        preferences.externalWrite(.dictionary(raw), forKey: PositionTable.preferenceKey, in: container)
    }

    func order(_ store: PositionTableStore, _ names: [String]) throws -> [String] {
        let keys = names.map(key)
        return try store.read().leftToRight.map(\.key).filter(keys.contains).map { $0.rawValue.components(separatedBy: "::").last! }
    }

    /// 1a: the Clock widens, so Control Center's value rises above the lowest snapshot value.
    @Test func floorRiseDoesNotWedgeRestore() throws {
        let (preferences, store, directory) = makeStore(table(["C": 169.5, "A": 300]))
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(key("A"), .after, key("C"), in: $0) })
        set(preferences, table(["A": 199, "C": 230], cc: 175))  // the clock widened by 24
        let outcome = try store.restore()
        #expect(try order(store, ["A", "C"]) == ["A", "C"])
        #expect(try store.read()[key("C")] == 193.5 && store.read()[key("A")] == 324)  // snapshot shifted by 24
        #expect(try store.read()[ItemKey("module:BentoBox-0")] == 175)
        #expect(!outcome.changes.isEmpty)
        #expect(try store.journal.load().isEmpty)
    }

    /// 1b: a changed key of a shape this package does not know is left alone, with a note.
    @Test func unknownKeyShapeDoesNotWedgeRestore() throws {
        let weird = "legacy-key-without-prefix"
        let (preferences, store, directory) = makeStore(table(["A": 300, "B": 260], extra: [weird: .real(400)]))
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(key("A"), .after, key("B"), in: $0) })
        set(preferences, table(["A": 200, "B": 260], extra: [weird: .real(500)]))
        let outcome = try store.restore()
        #expect(try order(store, ["A", "B"]) == ["A", "B"])
        #expect(try store.read().raw[weird] == .real(500))
        #expect(outcome.leftInPlace.map(\.key) == [weird])
        #expect(try store.journal.load().isEmpty)
    }

    /// 2: a new app N (not in the snapshot) keeps its place among its neighbours and never ties.
    @Test(arguments: [260.0, 220.0])
    func keysNotInTheSnapshotKeepTheirPlace(n: Double) throws {
        let (preferences, store, directory) = makeStore(table(["A": 300, "B": 260, "C": 200]))
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(key("C"), .before, key("A"), in: $0) })  // C to the front
        set(preferences, table(["C": 300, "A": 280, "N": n, "B": 200]))  // N appears between A and B; layout
        _ = try store.restore()
        let after = try store.read()
        #expect(try order(store, ["A", "B", "C", "N"]) == ["A", "N", "B", "C"])
        #expect(after[key("A")] == 300 && after[key("B")] == 260 && after[key("C")] == 200)
        #expect(!after.raw.contains { $0.key != key("N").rawValue && $0.value.number == after[key("N")] })
    }

    /// 3: a late key whose placement throws (its recorded predecessor is Control Center) is left in place,
    /// reported as such, and is not used as an anchor.
    @Test func placementFailureIsLeftInPlaceNotPlaced() throws {
        let (preferences, store, directory) = makeStore(table(["A": 300, "B": 260]))
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(key("A"), .after, key("B"), in: $0) })  // snapshot
        var raw = try store.read().raw
        raw[key("L").rawValue] = .real(100)  // a stale late entry right of Control Center
        set(preferences, raw)
        try store.write(plan: { try PositionPlanner.move(key("L"), .before, key("B"), in: $0) })
        #expect(try store.journal.load().table.touched[key("L").rawValue]?.snapshotPredecessor == "module:BentoBox-0")
        let outcome = try store.restore()
        #expect(!outcome.placed.contains(key("L")))
        #expect(outcome.leftInPlace.map(\.key).contains(key("L").rawValue))
    }

    /// 4: the re-send nudge takes neighbours among every key and never ties an undrawn one.
    @Test(arguments: [201.0, 200.5])
    func resendNudgeRespectsUndrawnKeys(u: Double) throws {
        let table = PositionTable(raw: table(["B": 260, "U": u, "K": 200]))
        let present: Set<ItemKey> = [key("B"), key("K"), .clock, ItemKey("module:BentoBox-0")]
        let changes = try MenuBarController.plan(key("K"), .after, key("B"), in: table, present: present, resend: true)
        #expect(changes.count == 1)
        let after = table.applying(changes)
        #expect(after.leftToRight.map(\.key).filter { [key("B"), key("U"), key("K")].contains($0) } == [key("B"), key("U"), key("K")])
        #expect(!after.raw.contains { $0.key != key("K").rawValue && $0.value.number == after[key("K")] })
    }

    // MARK: Round 5

    /// B1 (Opus): a key not in the snapshot attaches to an untouched snapshot neighbour, not to one Rebrab moved.
    @Test func newKeyDoesNotFollowAMovedNeighbour() throws {
        let (preferences, store, directory) = makeStore(table(["A": 400, "B": 300, "C": 250, "D": 200]))
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(key("B"), .after, key("C"), in: $0) })  // takes the snapshot
        var raw = try store.read().raw
        raw[key("N").rawValue] = .real(500)  // a new app at the far left
        set(preferences, raw)
        try store.write(plan: { try PositionPlanner.move(key("D"), .before, key("A"), in: $0) })  // D between N and A
        _ = try store.restore()
        #expect(try order(store, ["N", "A", "B", "C", "D"]) == ["N", "A", "B", "C", "D"])
    }

    /// B2 (Muse): a snapshot target that ties a key which stays (an unknown-shape key left as it is) is left
    /// in place, and the rest restores.
    @Test func targetTyingAStayingKeyIsLeftInPlace() throws {
        let weird = "legacy-key"
        let (preferences, store, directory) = makeStore(table(["A": 300, "B": 260, "C": 200], extra: [weird: .real(400)]))
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(key("A"), .after, key("C"), in: $0) })
        set(preferences, table(["A": 180, "B": 250, "C": 220], extra: [weird: .real(300)]))  // A's target 300 ties legacy-key
        let outcome = try store.restore()
        let after = try store.read()
        #expect(outcome.leftInPlace.map(\.key).contains(key("A").rawValue))
        #expect(after[key("B")] == 260 && after[key("C")] == 200)  // the rest restored
        #expect(after[key("A")] == 180 && after.raw[weird] == .real(300))
        #expect(!after.raw.contains { $0.key != key("A").rawValue && $0.value.number == after[key("A")] })
    }
}
