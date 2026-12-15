import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// Stands in for MenuBarAgent: draws the table's keys by rank from the trailing edge. It can hide keys, and
/// it can ignore writes until the n-th one (as MenuBarAgent ignored an ungranted write).
final class SimulatedBar: BarReading, @unchecked Sendable {
    let preferences: InMemoryPreferences
    let container: PreferenceContainer
    var hidden: Set<ItemKey> = []
    var acceptFromWrite = 1
    /// What macOS's auto-hidden menu bar reads as: a bar that lists nothing, or a read that fails.
    var read = Read.drawn
    enum Read { case drawn, empty, fails }
    struct ReadFailed: Error {}
    private var initial: PositionTable?
    var snapshotsWhileLocked = 0

    init(_ preferences: InMemoryPreferences, _ container: PreferenceContainer) {
        self.preferences = preferences
        self.container = container
        initial = try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: container))
    }

    func snapshot() throws -> MenuBarSnapshot {
        if testLock.isHeldHere { snapshotsWhileLocked += 1 }
        switch read {
        case .drawn: break
        case .empty: return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [])
        case .fails: throw ReadFailed()
        }
        let live = try PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: container))
        let source = preferences.writeCount >= acceptFromWrite ? live : (initial ?? live)
        var items: [DrawnItem] = []
        var maxX: CGFloat = 1700
        for (index, entry) in source.leftToRight.reversed().enumerated() where !hidden.contains(entry.key) && live[entry.key] != nil {
            let width: CGFloat = entry.key.isClock ? 100 : 30
            let frame = CGRect(x: maxX - width, y: 0, width: width, height: 24)
            maxX -= width
            switch entry.key {
            case .module(let name):
                items.append(DrawnItem(kind: .systemItem, frame: frame, ownerPID: 1, identifier: "sim.\(name)", label: name, childIndex: index))
            case .status(let location, let name):
                items.append(DrawnItem(kind: .statusItem, frame: frame, ownerPID: Int32(abs(location.hashValue % 30_000) + 100), bundleID: location,
                                       bundlePath: "/Applications/\(location).app", executableName: location, label: name, childIndex: index))
            case .other: continue
            }
        }
        return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: items)
    }

    func settledSnapshot(timeout: TimeInterval, interval: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
}

@Suite(.serialized) struct ControllerTests {
    let A = ItemKey("status:com.example.a::A"), B = ItemKey("status:com.example.b::B")
    let C = ItemKey("status:com.example.c::C"), D = ItemKey("status:com.example.d::D")

    func make(_ values: [ItemKey: Double], tracked: TrackedApplications? = nil) -> (MenuBarController, InMemoryPreferences, SimulatedBar, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-controller-\(UUID().uuidString)")
        var raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(151)]
        for (key, value) in values { raw[key.rawValue] = .real(value) }
        var initial: [PreferenceContainer: [String: PlistValue]] = [.menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(raw)]]
        if let tracked { initial[.controlCenter(home: "/nonexistent")] = [TrackedApplications.preferenceKey: try! tracked.plist()] }
        let preferences = InMemoryPreferences(initial)
        let bar = SimulatedBar(preferences, .menuBar(home: "/nonexistent"))
        let controller = MenuBarController(stateDirectory: directory, preferences: preferences, home: "/nonexistent", lock: testLock,
                                           reader: bar, requiresGrants: false, confirmTimeout: 0.3)
        return (controller, preferences, bar, directory)
    }

    /// Blocker 3: moving an item that is not drawn succeeds by read-back rank and says to recheck on reveal.
    @Test func movingAHiddenItemReportsRecheckOnReveal() throws {
        let (controller, _, bar, directory) = make([A: 200, B: 260, C: 320])
        defer { try? FileManager.default.removeItem(at: directory) }
        bar.hidden = [C]
        let report = try controller.move(C, .after, A)
        #expect(report.status == .recheckOnReveal)
        #expect(try controller.table.read().leftToRight.map(\.key).filter { [A, B, C].contains($0) } == [B, A, C])
        bar.hidden = [B]
        #expect(try controller.move(A, .before, B).status == .recheckOnReveal)
    }

    /// Blocker 3: when AX disagrees, the move is planned and written again (here MenuBarAgent ignores the first write).
    @Test func disagreementReplansAndResends() throws {
        let (controller, preferences, bar, directory) = make([A: 200, B: 260, C: 320])
        defer { try? FileManager.default.removeItem(at: directory) }
        bar.acceptFromWrite = 2
        let report = try controller.move(A, .before, C)
        #expect(report.status == .confirmed)
        #expect(report.rounds == 2)
        #expect(preferences.writeCount == 2)
        #expect(report.confirmation == "AX alone (owner+label+width)")
    }

    /// Should 10: two moves in one process, both confirmed by AX.
    @Test func twoMovesInOneProcess() throws {
        let (controller, _, _, directory) = make([A: 200, B: 260, C: 320, D: 380])
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try controller.move(D, .after, A).status == .confirmed)
        #expect(try controller.move(A, .before, C).status == .confirmed)
        #expect(try controller.table.read().leftToRight.map(\.key).filter { [A, B, C, D].contains($0) } == [A, C, B, D])
    }

    /// Blocker 2: the lock is shared across processes (a second descriptor stands in for another process),
    /// released before AX confirmation, and each journal write records the writing build.
    @Test func writesWaitForTheMechanismLockAndReleaseItBeforeConfirming() throws {
        let (controller, preferences, bar, directory) = make([A: 200, B: 260, C: 320])
        defer { try? FileManager.default.removeItem(at: directory) }
        let other = open(testLock.url.path, O_CREAT | O_RDWR, 0o600)
        #expect(other >= 0 && flock(other, LOCK_EX) == 0)
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread { _ = try? controller.move(A, .before, C); finished.signal() }
        thread.start()
        usleep(300_000)
        #expect(preferences.writeCount == 0)  // still waiting for the other process
        flock(other, LOCK_UN)
        close(other)
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(preferences.writeCount == 1)
        #expect(bar.snapshotsWhileLocked == 0)
        let journal = try controller.journal.load()
        #expect(journal.table.touched[A.rawValue]?.writes.first?.writer == BuildIdentity.current)
    }

    @Test func restoreChecksBothAuthorizationsUnderLock() throws {
        let list = TrackedApplications(pairs: [
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]), value: .dictionary(["isAllowed": .bool(true)])),
        ])
        let (controller, preferences, _, directory) = make([A: 200, B: 260, C: 320], tracked: list)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        _ = try controller.move(A, .before, C)
        let initialWrites = preferences.writeCount
        let pending = try controller.journal.load()
        let deny: @Sendable () throws -> Void = { throw WriteError.unauthorized("manager active") }
        let refused = controller.restore(authorizeTrackedStep: deny, authorizeOrderStep: deny)
        #expect(refused.failures.count == 2)
        #expect(preferences.writeCount == initialWrites)
        #expect(try controller.journal.load() == pending)
        let onlyTracked = controller.restore(authorizeOrderStep: deny)
        #expect(onlyTracked.tracked?.replayed.map(\.key) == ["com.example.a"])
        #expect(onlyTracked.failures.count == 1)
        #expect(try !controller.journal.load().table.isEmpty)
    }

    /// Should 8: trackedApplications is restored first, even when the table restore fails; tracked-only leaves the table.
    @Test func restoreRunsTrackedFirstAndIndependently() throws {
        let list = TrackedApplications(pairs: [
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]), value: .dictionary(["isAllowed": .bool(true)])),
        ])
        let (controller, preferences, _, directory) = make([A: 200, B: 260, C: 320], tracked: list)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        _ = try controller.move(A, .before, C)
        let trackedOnly = controller.restore(scope: .trackedOnly)
        #expect(trackedOnly.tracked?.replayed.map(\.key) == ["com.example.a"])
        #expect(trackedOnly.table == nil && trackedOnly.failures.isEmpty)
        #expect(try !controller.journal.load().table.isEmpty)

        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        // The table now reads as refused (no Clock): the table restore fails, the tracked one still runs.
        preferences.externalWrite(.dictionary([A.rawValue: .real(1)]), forKey: PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))
        let report = controller.restore()
        #expect(report.tracked?.replayed.map(\.key) == ["com.example.a"])
        #expect(report.failures.count == 1 && report.failures[0].hasPrefix("table:"))
        #expect(try controller.allowance.read().isAllowed(bundleID: "com.example.a") == true)
    }

    /// Restore through the controller puts back the original order and confirms it by AX.
    @Test func restoreThroughTheControllerConfirmsByAX() throws {
        let (controller, preferences, _, directory) = make([A: 200, B: 260, C: 320, D: 380])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.move(D, .after, A)
        var raw = preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))!.dictionaryValue!
        for (key, value) in [D: 211.0, A: 271, B: 331, C: 391] { raw[key.rawValue] = .real(value) }
        preferences.externalWrite(.dictionary(raw), forKey: PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))
        let report = controller.restore()
        #expect(report.failures.isEmpty)
        // D (touched) and A, B, C (normalized by the simulated drag) go back to their snapshot values.
        #expect(Set(report.confirmedByAX) == [A, B, C, D])
        #expect(report.table?.restored == [A, B, C, D].sorted())
        let after = try controller.table.read()
        #expect(after.leftToRight.map(\.key).filter { [A, B, C, D].contains($0) } == [D, C, B, A])
        #expect(after[A] == 200 && after[B] == 260 && after[C] == 320)
    }

    /// #55: a bar read that lists nothing (macOS auto-hides the menu bar) or fails confirms nothing. The order isn't
    /// written, the journal is kept and the report says why, the tracked hides are still undone, and a second attempt is
    /// refused too. Once the bar can be read, the restore goes through and clears the journal.
    @Test(arguments: [SimulatedBar.Read.empty, .fails])
    func unreadableBarRefusesTheOrderRestore(read: SimulatedBar.Read) throws {
        let list = TrackedApplications(pairs: [
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]), value: .dictionary(["isAllowed": .bool(true)])),
        ])
        let (controller, _, bar, directory) = make([A: 200, B: 260, C: 320, D: 380], tracked: list)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        #expect(try controller.move(D, .after, A).status == .confirmed)
        let moved = try controller.table.read()

        bar.read = read
        for attempt in 1 ... 2 {
            let report = controller.restore()
            #expect(report.barUnreadable, "attempt \(attempt)")
            #expect(report.failures == [MenuBarController.RestoreReport.unreadableBarFailure], "attempt \(attempt)")
            #expect(report.table == nil && !report.journalCleared, "attempt \(attempt)")
            #expect(try controller.table.read() == moved, "nothing is written on attempt \(attempt)")
            #expect(try !controller.journal.load().table.isEmpty, "the journal is kept on attempt \(attempt)")
        }
        #expect(try controller.allowance.read().isAllowed(bundleID: "com.example.a") == true, "the tracked hides need no bar read")

        bar.read = .drawn
        let report = controller.restore()
        #expect(report.failures.isEmpty && !report.barUnreadable)
        #expect(report.confirmedByAX.contains(D))
        #expect(report.journalCleared)
        #expect(try controller.journal.load().table.isEmpty)
        #expect(try controller.table.read().leftToRight.map(\.key).filter { [A, B, C, D].contains($0) } == [D, C, B, A])
    }
}

@Suite(.serialized) struct DeferredClearTests {
    let A = ItemKey("status:com.example.a::A"), B = ItemKey("status:com.example.b::B"), C = ItemKey("status:com.example.c::C")

    /// Round 4 item 5: the journal is cleared only after AX confirms, and only if unchanged since restore read it.
    @Test func journalIsKeptWhenAXDisagreesAndClearedOnlyIfUnchanged() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-clear-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.menuBar(home: "/nonexistent")
        let raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(151),
                                         A.rawValue: .real(200), B.rawValue: .real(260), C.rawValue: .real(320)]
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(raw)]])
        func controller(_ bar: SimulatedBar) -> MenuBarController {
            MenuBarController(stateDirectory: directory, preferences: preferences, home: "/nonexistent", lock: testLock,
                              reader: bar, requiresGrants: false, confirmTimeout: 0.3)
        }
        #expect(try controller(SimulatedBar(preferences, container)).move(A, .before, C).status == .confirmed)
        // MenuBarAgent ignores the restore's write: the bar keeps showing the moved order.
        let frozen = SimulatedBar(preferences, container)
        frozen.acceptFromWrite = preferences.writeCount + 10
        let report = controller(frozen).restore()
        #expect(report.failures.contains { $0.contains("journal kept") })
        #expect(!report.journalCleared)
        let kept = try controller(frozen).journal.load()
        #expect(!kept.table.isEmpty)
        // Clearing refuses when the journal changed since the restore read it.
        let store = controller(frozen).table
        var changed = kept
        changed.recordTrackedWrite(bundleID: "com.example.other", previous: true, written: false)
        try store.journal.save(changed)
        #expect(try store.clearOrderJournal(ifUnchangedFrom: kept) == false)
        let changedRead = try store.journal.load()  // as a restore would have read it
        #expect(try store.clearOrderJournal(ifUnchangedFrom: changedRead) == true)
        #expect(try store.journal.load().table.isEmpty)
    }

    /// #65: a restore retried after AX disagreed has nothing left to write. It confirms the snapshot's keys by AX before it
    /// clears the journal, keeps the journal while AX still disagrees, and clears it once the bar draws the table.
    @Test func retryWithNothingToWriteConfirmsBeforeClearing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.menuBar(home: "/nonexistent")
        let raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(151),
                                         A.rawValue: .real(200), B.rawValue: .real(260), C.rawValue: .real(320)]
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(raw)]])
        func controller(_ bar: SimulatedBar) -> MenuBarController {
            MenuBarController(stateDirectory: directory, preferences: preferences, home: "/nonexistent", lock: testLock,
                              reader: bar, requiresGrants: false, confirmTimeout: 0.3)
        }
        #expect(try controller(SimulatedBar(preferences, container)).move(A, .before, C).status == .confirmed)
        // MenuBarAgent ignores the restore's write: the bar keeps showing the moved order.
        let frozen = SimulatedBar(preferences, container)
        frozen.acceptFromWrite = preferences.writeCount + 10
        let first = controller(frozen).restore()
        #expect(first.table?.changes.isEmpty == false)
        #expect(!first.journalCleared && first.failures.contains { $0.contains("AX shows a different order") })

        // The retry finds the table already restored, so it writes nothing, and the bar still disagrees.
        let writes = preferences.writeCount
        let retry = controller(frozen).restore()
        #expect(retry.table?.changes.isEmpty == true)
        #expect(preferences.writeCount == writes)
        #expect(!retry.journalCleared)
        #expect(retry.failures.contains { $0.contains("AX shows a different order") && $0.contains(A.rawValue) })
        #expect(try !controller(frozen).journal.load().table.isEmpty)

        // Once the bar draws the table as it stands, the retry confirms the snapshot's keys and clears the journal.
        let drawn = SimulatedBar(preferences, container)
        let confirmed = controller(drawn).restore()
        #expect(confirmed.table?.changes.isEmpty == true)
        #expect(confirmed.failures.isEmpty)
        #expect(Set(confirmed.confirmedByAX).isSuperset(of: [A, B, C]))
        #expect(confirmed.journalCleared)
        #expect(try controller(drawn).journal.load().table.isEmpty)
    }
}

@Suite struct HardeningTests {
    @Test func journalFromANewerBuildIsRefusedAndACorruptOneIsQuarantined() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock)
        try Data(#"{"version": 99}"#.utf8).write(to: store.url)
        #expect(throws: JournalError.newerVersion(99)) { try store.load() }
        try Data("not json".utf8).write(to: store.url)
        // E: quarantine is reported on every load (so writes and restore refuse) until acknowledged.
        #expect(throws: JournalError.self) { try store.load() }
        #expect(!FileManager.default.fileExists(atPath: store.url.path))
        #expect(store.pendingQuarantines().count == 1)
        #expect(throws: JournalError.self) { try store.load() }
        #expect(throws: JournalError.self) { try store.update { $0.recordTrackedWrite(bundleID: "x", previous: true, written: false) } }
        let acknowledged = try store.acknowledgeQuarantine()
        #expect(acknowledged.count == 1 && FileManager.default.fileExists(atPath: acknowledged[0].path))
        #expect(try store.load().isEmpty)
    }

    @Test func maxAttemptsIsAtLeastOne() {
        let store = PositionTableStore(preferences: InMemoryPreferences(), journal: JournalStore(url: URL(fileURLWithPath: "/tmp/x"), lock: testLock), maxAttempts: 0)
        #expect(store.maxAttempts == 1)
    }

    @Test func lockIsReentrantInProcess() throws {
        let value = try testLock.withLock { try testLock.withLock { 7 } }
        #expect(value == 7 && !testLock.isHeldHere)
    }
}
