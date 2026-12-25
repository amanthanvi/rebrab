//
//  MenuBarWalkConcurrencyTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw
import ThawAXCore

private nonisolated final class WalkFixtureApp: NSRunningApplication, @unchecked Sendable {
    private let pid: pid_t

    init(_ pid: pid_t) {
        self.pid = pid
        super.init()
    }

    override var processIdentifier: pid_t { pid }
    override var bundleIdentifier: String? { "com.example.walk.\(pid)" }
    override var activationPolicy: NSApplication.ActivationPolicy { .regular }
}

/// The walk over the test host's running apps, with a reader that stands in for Accessibility.
@Suite("Menu bar walk concurrency", .serialized)
struct MenuBarWalkConcurrencyTests {
    typealias Provider = MenuBarItemAXProvider

    /// The record of slow apps and the walk's slots are shared by the whole process, so one test's
    /// missed deadline would make the next skip that app, and a read it left running would hold a slot.
    init() {
        Provider.slowResponders.withLock { $0 = SlowResponderLedger() }
        Provider.walkSlots.reset()
    }

    /// Slots of the walk's own sizes, for one test.
    static func slots(shared: Int = Provider.walkConcurrency, reserved: Int = Provider.reservedWalkSlots, parkedCap: Int = Provider.parkedWalkReadCap) -> Provider.WalkSlots {
        Provider.WalkSlots(shared: shared, reserved: reserved, parkedCap: parkedCap)
    }

    /// Limits no read here can miss, for tests that are not about a slow app, and slots of its own.
    static func patientReader(
        apps: [NSRunningApplication],
        slots: Provider.WalkSlots = MenuBarWalkConcurrencyTests.slots(),
        read: @escaping @Sendable (NSRunningApplication) -> [Provider.RawItem]
    ) -> Provider.WalkReader {
        var reader = Provider.WalkReader(runningApps: { apps }, isTrusted: { true }, read: { app, _, _, _, _ in (read(app), true, nil) })
        reader.perAppBudget = .seconds(30)
        reader.minimumBudget = .seconds(60)
        reader.absences = Provider.ExtrasBarAbsences(initialState: ExtrasBarAbsenceLedger())
        reader.slots = slots
        return reader
    }

    static var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
    }

    /// Every running app but the test host, whose own read waits on the main actor the rest of the suite keeps busy.
    static var otherApps: [NSRunningApplication] {
        runningApps.filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    /// Apps other than the test host that can show items, to give the fake reader something to answer.
    static var itemOwners: [NSRunningApplication] {
        runningApps.filter {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && $0.activationPolicy != .prohibited
        }
    }

    static var itemOwner: NSRunningApplication? {
        itemOwners.first
    }

    /// A different app from itemOwner, so the cooldown a slow read leaves can't reach the other tests.
    static var slowOwner: NSRunningApplication? {
        itemOwners.dropFirst().first
    }

    /// A dozen apps with both owners among them: enough to read several at once. Every running app
    /// is hundreds of reads on a busy machine, which runs the walk out of its budget before the owner.
    static var sampledApps: [NSRunningApplication] {
        let owners = Array(itemOwners.prefix(2))
        let chosen = Set(owners.map(\.processIdentifier))
        return owners + otherApps.filter { !chosen.contains($0.processIdentifier) }.prefix(10)
    }

    /// The name the walk knows an app by.
    static func walkBundleID(of app: NSRunningApplication) -> String {
        app.bundleIdentifier ?? app.localizedName ?? "(pid \(app.processIdentifier))"
    }

    /// A background-only app that had no items last session, so nothing but the ledger decides whether it is read.
    private static var knownEmptyApp: NSRunningApplication? {
        let formerHosts = UnseenMenuBarHosts.formerHosts()
        return otherApps.first { $0.activationPolicy == .prohibited && !formerHosts.contains(walkBundleID(of: $0)) }
    }

    static func item(for pid: pid_t, x: CGFloat = 1200) -> Provider.RawItem {
        Provider.RawItem(
            namespace: .string("com.example.walk"),
            identityTitle: "Walk",
            displayTitle: "Walk",
            bounds: CGRect(x: x, y: 4, width: 24, height: 22),
            ownerPID: pid
        )
    }

    @Test(
        "Several apps are read at once, never more than the limit, and every app is read once",
        .enabled(if: MenuBarWalkConcurrencyTests.itemOwner != nil, "needs an app besides the test host")
    )
    func readsAppsInParallel() async throws {
        let owner = try #require(Self.itemOwner).processIdentifier
        let log = WalkReadLog()
        let apps = Self.sampledApps
        let reader = Self.patientReader(apps: apps) { app in
            log.enter(app.processIdentifier)
            Thread.sleep(forTimeInterval: 0.05)
            log.leave()
            return app.processIdentifier == owner ? [Self.item(for: owner)] : []
        }

        let (snapshot, _) = await Provider.enumerateMenuBarItemsResilient(
            state: MenuBarScanState(),
            scope: .discovery,
            priorityPIDs: [],
            reader: reader
        )

        #expect(log.peak <= Provider.walkConcurrency)
        #expect(log.peak > 1)
        #expect(Set(log.read).count == log.read.count)
        #expect(snapshot.items.contains { $0.ownerPID == owner })
    }

    @Test("A new app blocks moves but only a previously seen item can block owner freshness", arguments: [false, true])
    func appLaunchedSinceDiscoveryDoesNotBlockKnownOwners(previouslySeen: Bool) async {
        // The provider also merges drawn-only items. A live PID can bring a real icon
        // into an otherwise synthetic discovery even when this reader returns no items.
        let known = WalkFixtureApp(1_000_002)
        let other = WalkFixtureApp(1_000_003)
        let owner = known.processIdentifier
        func reader(_ apps: [NSRunningApplication]) -> Provider.WalkReader {
            Self.patientReader(apps: apps) { app in
                [Self.item(for: app.processIdentifier, x: app.processIdentifier == owner ? 1200 : 1250)]
            }
        }
        let apps = [known, other]
        let before = previouslySeen ? apps : [known]

        let (_, state) = await Provider.enumerateMenuBarItemsResilient(
            state: Self.isolatedState(), scope: .discovery, priorityPIDs: [], reader: reader(before)
        )
        let (snapshot, _) = await Provider.enumerateMenuBarItemsResilient(
            state: state, scope: .requestedOwners, priorityPIDs: [owner], reader: reader(apps)
        )

        #expect(!snapshot.hasFreshMoveInventory, "a move still waits for the other app")
        #expect(snapshot.hasFreshOwnerInventory == !previouslySeen)
        #expect(snapshot.items.contains { $0.ownerPID == other.processIdentifier } == previouslySeen)
        #expect(!snapshot.freshItems.contains { $0.ownerPID == other.processIdentifier })
        #expect(snapshot.freshItems.contains { $0.ownerPID == owner })
    }

    @Test(
        "An app known to have no extras bar is left out unless it is requested, and the walk still completes",
        .enabled(
            if: MenuBarWalkConcurrencyTests.itemOwner != nil && MenuBarWalkConcurrencyTests.knownEmptyApp != nil,
            "needs an item owner and a background-only app besides the test host"
        )
    )
    func knownEmptyAppIsLeftOut() async throws {
        let owner = try #require(Self.itemOwner).processIdentifier
        let emptyApp = try #require(Self.knownEmptyApp)
        let empty = emptyApp.processIdentifier
        let log = WalkReadLog()
        let sampled = Self.sampledApps
        let apps = sampled.contains { $0.processIdentifier == empty } ? sampled : sampled + [emptyApp]
        let reader = Self.patientReader(apps: apps) { app in
            log.enter(app.processIdentifier)
            log.leave()
            return app.processIdentifier == owner ? [Self.item(for: owner)] : []
        }
        let now = ContinuousClock.now
        reader.absences.withLock { ledger in
            for instant in [now - ExtrasBarAbsenceLedger.confirmationDelay, now] {
                ledger.noteAnswer(.noAXServer, pid: empty, bundleID: Self.walkBundleID(of: emptyApp), now: instant)
            }
        }

        let (snapshot, state) = await Provider.enumerateMenuBarItemsResilient(
            state: MenuBarScanState(), scope: .discovery, priorityPIDs: [], reader: reader
        )
        #expect(!log.read.contains(empty))
        #expect(log.read.contains(owner))
        #expect(snapshot.completed)
        #expect(snapshot.knownInventory.isFresh)
        #expect(snapshot.items.contains { $0.ownerPID == owner })

        _ = await Provider.enumerateMenuBarItemsResilient(
            state: state, scope: .requestedOwners, priorityPIDs: [empty], reader: reader
        )
        #expect(log.read.contains(empty))
    }

    @Test("Background-only apps are read after every app that can show items")
    func backgroundOnlyAppsGoLast() {
        let apps = Self.runningApps
        let background = Provider.backgroundOnlyPIDs(among: apps)
        #expect(background == Set(apps.filter { $0.activationPolicy == .prohibited }.map(\.processIdentifier)))
        var state = MenuBarScanState<Provider.RawItem>()
        let pass = state.begin(owners: apps.map(\.processIdentifier), priorityOwners: [], deferredOwners: background)
        let firstBackground = pass.owners.firstIndex { background.contains($0) } ?? pass.owners.count
        #expect(pass.owners[firstBackground...].allSatisfy { background.contains($0) })
    }

    @Test("An app that misses its deadline is skipped and the walk reports itself incomplete")
    func slowAppTruncatesTheWalk() async throws {
        let slow = WalkFixtureApp(1_000_001)
        let pid = slow.processIdentifier
        let gate = WalkGate(safety: 60)
        let log = WalkReadLog()
        let timers = HandWalkTimers()
        let slots = Self.slots()
        let reader = Self.gatedReader(apps: [slow], slots: slots, gate: gate, log: log, timers: timers)
        let walk = Task { await Self.discovery(reader) }
        defer {
            gate.open()
            walk.cancel()
        }

        try #require(await walkEventually { log.read == [pid] }, "The slow read started")
        try #require(timers.fire(.budget, owner: pid) == 1, "The slow read armed its budget")
        let snapshot = await walk.value
        #expect(!snapshot.completed)
        #expect(!log.hasReturned(pid), "The walk returned while the read was still blocked")
        #expect(Provider.slowResponders.withLock { $0.strikes(for: pid) } == 1)
        gate.open()
        #expect(await walkEventually { slots.isIdle })
    }

    @Test("The live per-app budget fires and honors cancellation")
    func liveBudgetTimer() async throws {
        let timers = Provider.WalkTimers.live
        let elapsed = WalkBox(Duration.zero)
        let cancelledTimerFired = WalkBox(false)
        let sentinel = DispatchSemaphore(value: 0)
        let started = ContinuousClock.now
        let cancel = timers.schedule(.budget, 1, .milliseconds(100)) {
            elapsed.set(started.duration(to: .now))
            // With no delay, the pending callback is already queued when cancellation returns.
            let cancelPending = timers.schedule(.budget, 2, .zero) { cancelledTimerFired.set(true) }
            cancelPending()
            _ = timers.schedule(.budget, 3, .zero) { sentinel.signal() }
        }
        defer { cancel() }

        try #require(await Provider.onReadQueue { sentinel.wait(timeout: .now() + 5) == .success }, "The live budget timer fired")
        #expect(elapsed.value >= .milliseconds(80), "The budget timer waited for its delay")
        #expect(!cancelledTimerFired.value)
    }

    @Test("Without Accessibility the walk reads nothing")
    func untrustedWalkReadsNothing() async {
        let log = WalkReadLog()
        let reader = Provider.WalkReader(isTrusted: { false }, read: { app, _, _, _, _ in
            log.enter(app.processIdentifier)
            return ([], true, nil)
        })

        let (snapshot, _) = await Provider.enumerateMenuBarItemsResilient(
            state: MenuBarScanState(),
            scope: .discovery,
            priorityPIDs: [],
            reader: reader
        )

        #expect(log.read.isEmpty)
        #expect(snapshot.items.isEmpty && !snapshot.completed && snapshot.knownInventory == .none, "it can't stand for the bar")
    }

    @Test("The walk reads with a shorter timeout than presses and moves, and an element with no children gives none")
    func walkTimeoutIsShort() {
        #expect(Provider.walkMessagingTimeout <= 0.25)
        let unanswered = AXElement.application(-1)
        #expect(Provider.walkChildren(of: unanswered).isEmpty)
    }
}
