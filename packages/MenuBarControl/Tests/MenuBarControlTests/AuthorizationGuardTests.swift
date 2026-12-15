import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// Live authorization checks inside `PositionTableStore`, `AppAllowanceStore`, and `MenuBarController.restore` (wringer 01#6).
@Suite(.serialized) struct AuthorizationGuardTests {
    let container = PreferenceContainer.menuBar(home: "/nonexistent")
    let tracked = PreferenceContainer.controlCenter(home: "/nonexistent")
    let a = ItemKey("status:com.example.a::A")
    let b = ItemKey("status:com.example.b::B")
    let c = ItemKey("status:com.example.c::C")

    var baseTable: [String: PlistValue] {
        [
            "module:Clock": .real(0),
            "module:BentoBox-0": .real(151),
            a.rawValue: .real(200),
            b.rawValue: .real(260),
            c.rawValue: .real(320),
        ]
    }

    func makeTableStore() -> (InMemoryPreferences, PositionTableStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-auth-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(baseTable)]])
        let store = PositionTableStore(
            preferences: preferences,
            container: container,
            journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock)
        )
        return (preferences, store, directory)
    }

    func makeAllowanceStore() throws -> (InMemoryPreferences, AppAllowanceStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-auth-\(UUID().uuidString)")
        let list = TrackedApplications(pairs: [
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]), value: .dictionary(["isAllowed": .bool(true)])),
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.b")])]), value: .dictionary(["isAllowed": .bool(true)])),
        ])
        let preferences = InMemoryPreferences([tracked: [TrackedApplications.preferenceKey: try list.plist()]])
        let store = AppAllowanceStore(
            preferences: preferences,
            container: tracked,
            journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock)
        )
        return (preferences, store, directory)
    }

    @Test func positionTableWriteRefusesImmediatelyWhenUnauthorized() throws {
        let (preferences, store, directory) = makeTableStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: WriteError.unauthorized("Accessibility revoked")) {
            try store.write(
                plan: { try PositionPlanner.move(a, .before, b, in: $0) },
                authorizeBeforeWrite: { throw WriteError.unauthorized("Accessibility revoked") }
            )
        }
        #expect(preferences.writeCount == 0)
        #expect(try store.journal.load().isEmpty)
    }

    @Test func positionTableWriteRollsBackUncommittedJournalWithoutErasingPriorCommits() throws {
        let (preferences, store, directory) = makeTableStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        // First write commits A and creates table.original + A's journal entry.
        _ = try store.write(plan: { try PositionPlanner.move(a, .before, b, in: $0) })
        let priorJournal = try store.journal.load()
        #expect(preferences.writeCount == 1)

        // Second write loses authorization on the final check right before preferences.write (4th call in attempt 1).
        let checks = Counter()
        #expect(throws: WriteError.unauthorized("revoked before commit")) {
            try store.write(
                plan: { try PositionPlanner.move(a, .after, b, in: $0) },
                authorizeBeforeWrite: {
                    if checks.increment() >= 4 {
                        throw WriteError.unauthorized("revoked before commit")
                    }
                }
            )
        }
        #expect(preferences.writeCount == 1, "preferences.write must not run after final authorization failure")
        #expect(try store.journal.load() == priorJournal, "rollback restores exact prior journal without erasing A's committed entry")
    }

    @Test func positionTableWriteRefusesAfterRankChangeRetry() throws {
        let (preferences, store, directory) = makeTableStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reads = Counter()
        let allowed = FlagBox(true)
        preferences.afterRead = { prefs, _ in
            if reads.increment() == 1 {
                var table = prefs.externalRead(PositionTable.preferenceKey, in: PreferenceContainer.menuBar(home: "/nonexistent"))?.dictionaryValue ?? [:]
                table["status:com.example.c::C"] = .real(900)
                prefs.externalWrite(.dictionary(table), forKey: PositionTable.preferenceKey, in: PreferenceContainer.menuBar(home: "/nonexistent"))
                allowed.set(false)
            }
        }
        #expect(throws: WriteError.unauthorized("revoked before retry")) {
            try store.write(
                plan: { try PositionPlanner.move(a, .before, b, in: $0) },
                authorizeBeforeWrite: {
                    if !allowed.get() { throw WriteError.unauthorized("revoked before retry") }
                }
            )
        }
        #expect(preferences.writeCount == 0)
        #expect(try store.journal.load().isEmpty)
    }

    @Test func positionTableForgetRefusesWhenUnauthorized() throws {
        let (preferences, store, directory) = makeTableStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: WriteError.unauthorized("revoked")) {
            try store.forget([c], present: [], authorizeBeforeWrite: { throw WriteError.unauthorized("revoked") })
        }
        #expect(preferences.writeCount == 0)
        #expect(try store.read().raw[c.rawValue] == .real(320))
    }

    @Test func allowanceStoreRollsBackUncommittedJournalOnFinalAuthFailure() throws {
        let (preferences, store, directory) = try makeAllowanceStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try store.setAllowed(false, bundleID: "com.example.a")
        let priorJournal = try store.journal.load()
        #expect(preferences.writeCount == 1)

        let checks = Counter()
        #expect(throws: WriteError.unauthorized("revoked")) {
            _ = try store.setAllowed(false, bundleID: "com.example.b", authorizeBeforeWrite: {
                if checks.increment() >= 4 { throw WriteError.unauthorized("revoked") }
            })
        }
        #expect(preferences.writeCount == 1)
        #expect(try store.read().isAllowed(bundleID: "com.example.b") == true)
        #expect(try store.journal.load() == priorJournal)
    }

    @Test func controllerRestoreRefusesOrderStepWhenUnauthorizedWhileCompletingTrackedRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-restore-auth-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trackedList = TrackedApplications(pairs: [
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]), value: .dictionary(["isAllowed": .bool(true)])),
        ])
        let preferences = InMemoryPreferences([
            container: [PositionTable.preferenceKey: .dictionary(baseTable)],
            tracked: [TrackedApplications.preferenceKey: try trackedList.plist()],
        ])
        let bar = SimulatedBar(preferences, container)
        let controller = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: testLock,
            reader: bar,
            requiresGrants: false,
            confirmTimeout: 0.3
        )
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        _ = try controller.move(a, .before, c)
        let writesBeforeRestore = preferences.writeCount

        let report = controller.restore(scope: .all, authorizeOrderStep: {
            throw WriteError.unauthorized("Accessibility revoked")
        })
        #expect(report.tracked?.replayed.map(\.key) == ["com.example.a"], "tracked recovery still runs without Accessibility")
        #expect(try controller.allowance.read().isAllowed(bundleID: "com.example.a") == true)
        #expect(report.table == nil, "order restore is refused when Accessibility is revoked")
        #expect(!report.journalCleared)
        #expect(report.failures.contains { $0.contains("table:") && $0.contains("Accessibility revoked") })
        #expect(try !controller.journal.load().table.isEmpty, "order journal is preserved when order restore is refused")
        #expect(preferences.writeCount == writesBeforeRestore + 1, "only tracked restore wrote preferences, not order table")
    }

    @Test func controllerRestoreRefusesBeforeReadingBarWhenUnauthorizedAtEntry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-restore-entry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let preferences = InMemoryPreferences([
            container: [PositionTable.preferenceKey: .dictionary(baseTable)],
        ])
        let bar = CountingBarReader(base: SimulatedBar(preferences, container))
        let controller = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: testLock,
            reader: bar,
            requiresGrants: false,
            confirmTimeout: 0.3
        )
        _ = try controller.move(a, .before, c)
        let readsBeforeRestore = bar.readCount

        // Guards MenuBarController.swift:280 specifically: refusing before settledSnapshot runs zero bar reads.
        let report = controller.restore(scope: .all, authorizeOrderStep: {
            throw WriteError.unauthorized("revoked before order step")
        })
        #expect(bar.readCount == readsBeforeRestore, "early order-step check must block AX bar reading before table.restore")
        #expect(report.table == nil)
        #expect(!report.journalCleared)
        #expect(try !controller.journal.load().table.isEmpty)
    }

    @Test func controllerRestoreRefusesOrderJournalClearWhenUnauthorizedAfterConfirmation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-restore-clear-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let preferences = InMemoryPreferences([
            container: [PositionTable.preferenceKey: .dictionary(baseTable)],
        ])
        let allowed = FlagBox(true)
        let bar = CountingBarReader(base: SimulatedBar(preferences, container)) {
            // confirmOrder calls reader.snapshot() AFTER table.restore has already finished:
            // flipping trust here makes MenuBarController's pre-clear guard (:317) the SOLE remaining check.
            allowed.set(false)
        }
        let controller = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: testLock,
            reader: bar,
            requiresGrants: false,
            confirmTimeout: 0.3
        )
        _ = try controller.move(a, .before, c)
        // Re-allow after setup move; confirmOrder's snapshot() will flip `allowed` to false after table.restore finishes.
        allowed.set(true)

        let report = controller.restore(scope: .all, authorizeOrderStep: {
            if !allowed.get() {
                throw WriteError.unauthorized("revoked before journal clear")
            }
        })
        #expect(report.table != nil, "table.restore succeeded while still authorized")
        #expect(!report.journalCleared, "unauthorized check before clearOrderJournal must block clearing the order journal")
        #expect(try !controller.journal.load().table.isEmpty, "order journal must remain intact")
        #expect(report.failures.contains { $0.contains("revoked before journal clear") })
    }

    @Test func withAccessRetryRefusesAfterBookmarkReactivationWhenUnauthorized() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-bookmark-retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let preferences = InMemoryPreferences([:])
        var controller = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: testLock,
            requiresGrants: true,
            confirmTimeout: 0.1
        )
        let allowed = FlagBox(true)
        let reactivations = AtomicInt()
        controller.reactivateGrant = { _ in
            _ = reactivations.increment()
            // Accessibility is revoked during bookmark reactivation before the retry body runs.
            allowed.set(false)
            return .bookmark(refreshed: true)
        }
        let bodyAttempts = AtomicInt()
        #expect(throws: WriteError.unauthorized("revoked during bookmark retry")) {
            _ = try controller.withAccess(.tracked, authorizeBeforeRetry: {
                if !allowed.get() { throw WriteError.unauthorized("revoked during bookmark retry") }
            }) {
                _ = bodyAttempts.increment()
                throw PreferenceError.accessDenied(path: "/nonexistent")
            }
        }
        #expect(reactivations.current == 1)
        #expect(bodyAttempts.current == 1, "retry body must never run after authorizeBeforeRetry refuses")
    }
    @MainActor
    @Test func assessmentInvalidatesPendingAssertionBeforeStaleReply() async throws {
        let assessment = AssessmentModeController()
        let assertion = RecordingAssessmentAssertion()
        let reply = HeldAssessmentReply()
        let activation = Task {
            try await assessment.activate(assertion, allowedBundleIDs: ["com.example.fixture"], systemItems: [], timeout: 2) {
                reply.complete = $0
            }
        }
        for _ in 0 ..< 100 where reply.complete == nil { await Task.yield() }
        let complete = try #require(reply.complete)
        assessment.invalidate()
        #expect(assertion.invalidations == 1)

        complete(nil)
        do {
            try await activation.value
            Issue.record("The stale activation installed its assertion")
        } catch AssessmentError.superseded {
            #expect(!assessment.isActive)
            #expect(assessment.allowedBundleIDs.isEmpty)
        }
    }

}

@MainActor
private final class HeldAssessmentReply {
    var complete: ((NSError?) -> Void)?
}

private final class RecordingAssessmentAssertion: NSObject {
    private(set) var invalidations = 0

    @objc func invalidate() {
        invalidations += 1
    }
}

private final class AtomicInt: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    var current: Int { lock.withLock { storage } }
    func increment() -> Int { lock.withLock { storage += 1; return storage } }
}

private final class CountingBarReader: BarReading, @unchecked Sendable {
    private let lock = NSLock()
    private let base: any BarReading
    private let onSnapshot: (@Sendable () -> Void)?
    private var reads = 0

    init(base: any BarReading, onSnapshot: (@Sendable () -> Void)? = nil) {
        self.base = base
        self.onSnapshot = onSnapshot
    }
    var readCount: Int { lock.withLock { reads } }

    func snapshot() throws -> MenuBarSnapshot {
        lock.withLock { reads += 1 }
        onSnapshot?()
        return try base.snapshot()
    }

    func settledSnapshot(timeout: TimeInterval, interval: TimeInterval) throws -> MenuBarSnapshot {
        lock.withLock { reads += 1 }
        return try base.settledSnapshot(timeout: timeout, interval: interval)
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func get() -> Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}
