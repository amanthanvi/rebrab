//
//  BarObservationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import os
import Testing
@testable import Thaw

/// The shared off-main bar and table observation (BarObservation): one read pair per scan pass, none on the main actor, shared
/// by #86's drawn projection, #76's folded listing and #129's fold verdict; a completion an invalidation overtook never publishes.
/// On a scratch store: a MenuBarItemManager writes Defaults (the failure ledger). Ten minutes,
/// since a time limit counts the wait at the store's gate, which a full run makes minutes long.
@MainActor
@Suite(.serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct BarObservationTests {
    /// Holds reads until released, without blocking a thread: waiters suspend.
    actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    /// Counts the read pairs taken, and those taken on the main thread; a read can be held until released.
    nonisolated final class CountingSource: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (reads: 0, onMain: 0))
        let gate = Gate()
        let holds: Bool
        let snapshot: MenuBarSnapshot?
        let table: PositionTable?
        var reads: Int { state.withLock { $0.reads } }
        var readsOnMain: Int { state.withLock { $0.onMain } }

        init(snapshot: MenuBarSnapshot?, table: PositionTable?, holds: Bool = false) {
            self.snapshot = snapshot
            self.table = table
            self.holds = holds
        }

        func release() async { await gate.open() }

        @concurrent
        func read() async -> (MenuBarSnapshot?, PositionTable?) {
            let onMain = pthread_main_np() != 0
            state.withLock { $0.reads += 1; if onMain { $0.onMain += 1 } }
            if holds { await gate.wait() }
            return (snapshot, table)
        }

        var work: @Sendable () async -> (MenuBarSnapshot?, PositionTable?) {
            { await self.read() }
        }
    }

    private static let pid: pid_t = 999_051
    private let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.b::B": .real(900)])

    /// A bar with B folded behind the indicator and the Clock.
    private func bar(agentPID: Int32 = 1) -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: agentPID, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: Self.pid, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 995, y: 1, width: 18, height: 30), ownerPID: 1,
                      identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
    }

    private func item(_ name: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: name.uppercased(), instanceIndex: 0),
            windowID: CGWindowID(x), ownerPID: 100, sourcePID: Self.pid,
            bounds: CGRect(x: x, y: 0, width: 32, height: 24), title: name.uppercased(), isOnScreen: true
        )
    }

    /// Runs body with an observation of its own as the shared one, reading from source: other suites' scans and invalidations
    /// reach the app's, not this.
    private func withSource(_ source: CountingSource?, _ body: () async throws -> Void) async rethrows {
        let observation = BarObservation()
        observation.source = { source?.work }
        try await BarObservation.$shared.withValue(observation) { try await body() }
    }

    @Test("One scan pass takes one read pair, off the main actor, and the drawn projection, the folded listing and the fold verdict all use it")
    func onePairPerPassOffTheMainActor() async throws {
        let source = CountingSource(snapshot: bar(), table: table)
        try await withSource(source) {
            let observation = BarObservation.shared
            // The pass's read.
            let reading = try #require(await observation.refresh())
            #expect(reading.snapshot != nil && reading.table != nil)
            // #86: the drawn projection's default read.
            let folded = item("b", x: 980)
            #expect(LayoutListingState().read([folded]) != nil, "placed from the read in hand")
            // #76: the folded listing's default inputs.
            let presence = NativeOverflowPresence()
            let main = CGMainDisplayID()
            presence.refresh(displays: [main]) { _ in true }
            let directory = FileManager.default.temporaryDirectory.appending(path: "BarObservationTests-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let control = MenuBarController(
                stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
                lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
            )
            let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
            #expect(await NativeOverflowSignals.listingInputs(store) != nil, "the pass's read, not another")
            await presence.list([folded], store: store)?.value
            // #129: the fold verdict.
            _ = MenuBarItemManager(barSettling: BarSettling()).ownControlsAreFolded()
            #expect(source.reads == 1, "one read pair for the whole pass")
            #expect(source.readsOnMain == 0, "never on the main actor")
        }
    }

    @Test("A pass that finds a read in flight joins it: still one read pair")
    func aPassJoinsTheReadInFlight() async throws {
        let source = CountingSource(snapshot: bar(), table: table, holds: true)
        try await withSource(source) {
            let observation = BarObservation.shared
            let first = Task { await observation.refresh() }
            let second = Task { await observation.refresh() }
            try await Task.sleep(for: .milliseconds(100))
            await source.release()
            let (a, b) = await (first.value, second.value)
            #expect(a?.generation == b?.generation)
            #expect(source.reads == 1)
        }
    }

    @Test("A read that an invalidation overtook never publishes, and an older completion never replaces a newer read")
    func anOutdatedCompletionNeverPublishes() async throws {
        let slow = CountingSource(snapshot: bar(agentPID: 1), table: table, holds: true)
        let observation = BarObservation()
        observation.source = { slow.work }
        let outdated = Task { await observation.refresh() }
        try await Task.sleep(for: .milliseconds(100))
        observation.invalidate() // a table write, a display change or a restart
        // A newer read lands first.
        let fresh = CountingSource(snapshot: bar(agentPID: 2), table: table)
        observation.source = { fresh.work }
        let newer = try #require(await observation.refresh())
        #expect(newer.snapshot?.agentPID == 2)
        await slow.release()
        _ = await outdated.value
        #expect(observation.current?.snapshot?.agentPID == 2, "the older completion didn't publish")
        #expect(observation.current?.generation == newer.generation)
    }

    @Test("No read while the live system may not be read: the drawn projection and the fold verdict find nothing, and nothing is read")
    func nothingReadWithoutASource() async {
        await withSource(nil) {
            let reading = await BarObservation.shared.refresh()
            #expect(reading?.snapshot == nil)
            #expect(LayoutListingState().read([item("b", x: 980)]) == nil)
            #expect(!MenuBarItemManager(barSettling: BarSettling()).ownControlsAreFolded())
        }
    }
}
