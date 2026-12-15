import Foundation
import Testing
@testable import MenuBarControlCore

@Suite struct JournalTests {
    let key = "status:com.example.app::Item-0"

    func table(_ values: [String: Double]) -> PositionTable {
        PositionTable(raw: values.mapValues(PlistValue.real))
    }

    @Test func firstTableWriteKeepsTheOriginalSnapshot() {
        var journal = Journal()
        let original = table(["module:Clock": 0, "module:BentoBox-0": 151, "a": 500, "b": 300, "c": 200])
        journal.recordTableWrite(before: original, changes: [PositionChange(key: ItemKey("a"), from: 500, to: 250)], writer: "test 1 (1)")
        let later = original.applying([PositionChange(key: ItemKey("a"), from: 500, to: 250)])
        journal.recordTableWrite(before: later, changes: [PositionChange(key: ItemKey("a"), from: 250, to: 400)])
        #expect(journal.table.original == original.raw)
        #expect(journal.table.touched["a"]?.writes.map(\.previous) == [.real(500), .real(250)])
        #expect(journal.table.touched["a"]?.writes.last?.written == .real(400))
    }

    func write(_ journal: inout Journal, _ table: PositionTable, _ changes: [PositionChange]) -> PositionTable {
        journal.recordTableWrite(before: table, changes: changes, writer: "test 1 (1)")
        return table.applying(changes)
    }

    @Test func writesRecordTheWritingBuild() {
        var journal = Journal()
        _ = write(&journal, table(["module:Clock": 0, "a": 500, "b": 300]), [PositionChange(key: ItemKey("a"), from: 500, to: 250)])
        #expect(journal.table.touched["a"]?.writes.first?.writer == "test 1 (1)")
        #expect(journal.table.touched["a"]?.afterSnapshot == nil)
    }

    /// A key that appeared after the snapshot records its nearest snapshot predecessor at its first move,
    /// skipping keys that are not in the snapshot.
    @Test func lateKeyRecordsItsSnapshotPredecessorAmongSnapshotKeysOnly() {
        var journal = Journal()
        let before = table(["module:Clock": 0, "z": 400, "c": 320, "a": 200])
        _ = write(&journal, before, [PositionChange(key: ItemKey("z"), from: 400, to: 175)])
        let later = table(["module:Clock": 0, "z": 175, "c": 320, "n": 290, "x": 260, "a": 200])
        _ = write(&journal, later, [PositionChange(key: ItemKey("x"), from: 260, to: 160)])
        #expect(journal.table.touched["x"]?.afterSnapshot == true)
        #expect(journal.table.touched["x"]?.snapshotPredecessor == "c")  // n is not a snapshot key
        // A second write to x does not change what was recorded at its first move.
        _ = write(&journal, later.applying([PositionChange(key: ItemKey("x"), from: 260, to: 160)]), [PositionChange(key: ItemKey("x"), from: 160, to: 165)])
        #expect(journal.table.touched["x"]?.snapshotPredecessor == "c")
        // Leftmost when first moved: no predecessor.
        let leftmost = table(["module:Clock": 0, "z": 175, "c": 320, "w": 700, "a": 200])
        _ = write(&journal, leftmost, [PositionChange(key: ItemKey("w"), from: 700, to: 150)])
        #expect(journal.table.touched["w"]?.afterSnapshot == true && journal.table.touched["w"]?.snapshotPredecessor == nil)
    }

    /// Round 5: a late key's recorded predecessor skips snapshot keys Rebrab moved (falling back to them).
    @Test func lateKeyPredecessorSkipsTouchedKeys() {
        var journal = Journal()
        let before = table(["module:Clock": 0, "z": 600, "a": 400, "b": 300])
        _ = write(&journal, before, [PositionChange(key: ItemKey("b"), from: 300, to: 500)])  // b moved between z and a
        let later = table(["module:Clock": 0, "z": 600, "b": 500, "x": 450, "a": 400])
        _ = write(&journal, later, [PositionChange(key: ItemKey("x"), from: 450, to: 350)])
        #expect(journal.table.touched["x"]?.snapshotPredecessor == "z")
        // Only a moved snapshot key to its left: fall back to it.
        var only = Journal()
        _ = write(&only, table(["module:Clock": 0, "a": 400, "b": 300]), [PositionChange(key: ItemKey("b"), from: 300, to: 500)])
        _ = write(&only, table(["module:Clock": 0, "b": 500, "x": 450, "a": 400]), [PositionChange(key: ItemKey("x"), from: 450, to: 350)])
        #expect(only.table.touched["x"]?.snapshotPredecessor == "b")
    }

    @Test func lateKeysAreOrderedDeterministically() {
        var journal = Journal()
        _ = write(&journal, table(["module:Clock": 0, "a": 400, "c": 200]), [PositionChange(key: ItemKey("c"), from: 200, to: 190)])
        let later = table(["module:Clock": 0, "a": 400, "x1": 360, "x2": 330, "x3": 300, "c": 190])
        _ = write(&journal, later, ["x3", "x1", "x2"].map { PositionChange(key: ItemKey($0), from: later[ItemKey($0)], to: 160) })
        #expect(journal.lateKeys.map(\.key.rawValue) == ["x1", "x2", "x3"])
        #expect(journal.lateKeys.allSatisfy { $0.predecessor == ItemKey("a") })
    }

    @Test func trackedRestoreComparesBooleansExactly() {
        var journal = Journal()
        journal.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false)
        journal.recordTrackedWrite(bundleID: "com.example.b", previous: true, written: false)
        #expect(journal.perAppHidden == ["com.example.a", "com.example.b"])
        // b was turned back on in System Settings after Rebrab hid it.
        let current: [String: PlistValue] = ["com.example.a": .bool(false), "com.example.b": .bool(true)]
        let plan = journal.trackedRestorePlan(current: { current[$0] })
        #expect(plan.replay == [.init(key: "com.example.a", value: .bool(true))])
        #expect(plan.alreadyRestored == ["com.example.b"])
    }

    @Test func trackedEntriesStayCompact() {
        var journal = Journal()
        for _ in 0..<50 {
            journal.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false)
            journal.recordTrackedWrite(bundleID: "com.example.a", previous: false, written: true, temporary: true)
        }
        #expect(journal.tracked["com.example.a"]?.writes.count == 2)
        #expect(journal.tracked["com.example.a"]?.original == .bool(true))
        // Shown again for good: back at its original value, nothing is left to undo.
        journal.recordTrackedWrite(bundleID: "com.example.a", previous: false, written: true)
        #expect(journal.tracked["com.example.a"] == nil)
    }

    /// G: a `present` reveal is temporary; if the process dies before hiding again, the app still counts as hidden.
    @Test func presentRevealStillCountsAsHidden() {
        var journal = Journal()
        journal.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false)
        journal.recordTrackedWrite(bundleID: "com.example.a", previous: false, written: true, temporary: true)
        #expect(journal.perAppHidden == ["com.example.a"])
        #expect(journal.perAppRevealedByPresent == ["com.example.a"])
        journal.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false)
        #expect(journal.perAppHidden == ["com.example.a"] && journal.perAppRevealedByPresent.isEmpty)
    }

    @Test func removingLastTouchedEntryDropsTheSnapshot() {
        var journal = Journal()
        journal.recordTableWrite(before: table(["a": 500]), changes: [PositionChange(key: ItemKey("a"), from: 500, to: 250)])
        journal.removeTable(keys: ["a"])
        #expect(journal.table.original == nil && journal.isEmpty)
    }

    @Test func numbersCompareAcrossIntegerAndReal() {
        #expect(PlistValue.same(.integer(300), .real(300)))
        #expect(!PlistValue.same(.integer(300), .real(300.5)))
        #expect(PlistValue.same(nil, nil))
        #expect(!PlistValue.same(nil, .real(0)))
        #expect(!PlistValue.same(.bool(true), .integer(1)))
    }

    @Test func storeRoundTripsAndWritesAtomically() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("journal-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock)
        #expect(try store.load() == Journal())
        try store.update { $0.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false) }
        let loaded = try store.load()
        #expect(loaded.tracked["com.example.a"]?.original == .bool(true))
        #expect(loaded.table.isEmpty)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.url.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
        try store.update { $0.removeTracked(keys: ["com.example.a"]) }
        #expect(!FileManager.default.fileExists(atPath: store.url.path))
    }

    @Test func plistValueCodableRoundTrip() throws {
        let value = PlistValue.dictionary(["a": .array([.integer(1), .real(1.5), .bool(true), .string("s"), .data(Data([9]))])])
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(PlistValue.self, from: data) == value)
    }

    @Test func plistValueKeepsNumberTypes() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["i": 3, "r": 3.0, "b": true] as NSDictionary, format: .binary, options: 0)
        let value = try PlistValue.decode(propertyList: data)
        #expect(value == .dictionary(["i": .integer(3), "r": .real(3), "b": .bool(true)]))
        #expect(try PlistValue.decode(propertyList: value.encoded()) == value)
    }

    @Test func inspectDoesNotQuarantineCorruptJournalOnDisk() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("journal-inspect-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("journal.json")
        try Data("not valid json".utf8).write(to: url)

        let store = JournalStore(url: url, lock: testLock)
        let inspection = try store.inspect()
        guard case .corrupt = inspection else {
            Issue.record("expected .corrupt, got \(inspection)")
            return
        }
        // Read-only inspection must leave the shared journal directory untouched.
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(store.pendingQuarantines().isEmpty)
    }
}
