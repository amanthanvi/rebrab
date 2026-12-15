//
//  CaptureLeaseTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #499: a capture lease lets one batch of a host's Capture show what that host's own Unlock opens, opens nothing else,
/// ends with its batch or any change to its host's grants, and fails at the read whatever else lapses. Through the gate's
/// own code, on a scratch store and a hand-moved clock; nothing draws.
@MainActor
@Suite("Capture reveal lease", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct CaptureLeaseTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults
    private let hostA = UUID(), hostB = UUID()
    private static let key = "com.fx:FX", sibling = "com.fx:FY", other = "com.other:O", shown = "com.shown:S"
    private static let unassigned = "com.uf:U"
    private static let cap = Constants.MenuBarTuning.revealCaptureLeaseCap

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    /// Hidden and Always Hidden locked, the assignment saved, A open with its own grant for sections, B open with none.
    private func gate(
        _ assignment: [String: MenuBarSectionName] = [key: .hidden, other: .hidden, shown: .visible],
        granting sections: [MenuBarSectionName] = [.hidden],
        lasting: Duration = RevealGate.longestUnlock
    ) -> RevealGate {
        RevealLockFixture.assign(assignment, in: defaults)
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden, .alwaysHidden])
        gate.presentationOpened(hostA)
        gate.presentationOpened(hostB)
        if !sections.isEmpty { grant(sections, in: hostA, on: gate, lasting: lasting) }
        return gate
    }

    /// A fresh grant for sections in host's current opening, installed as an Unlock's is, scheduling nothing.
    private func grant(_ sections: [MenuBarSectionName], in host: UUID, on gate: RevealGate, lasting: Duration = RevealGate.longestUnlock) {
        let grant = gate.grant(exactDeadline: gate.currentUptime() + lasting, epoch: gate.settings.epoch, isAuthenticated: true)
        gate.presentations.install(grant, for: sections, in: host, opening: gate.presentations.opening(of: host) ?? 0)
    }

    private func mint(_ ids: [String] = [key], on gate: RevealGate, in host: UUID? = nil) -> RevealGate.CaptureLease? {
        gate.beginCaptureLease(ids, for: .pressing(host ?? hostA, in: gate) ?? .init(id: UUID(), opening: 0), isSettingsProcess: false)
    }

    /// Counts the store's lease hook, set before the first mint so the gate keeps it.
    private func countingHook(_ gate: RevealGate) -> () -> Int {
        var calls = 0
        gate.presentations.onLeasesChanged = { calls += 1 }
        return { calls }
    }

    // MARK: W1, what it opens

    @Test("A lease opens its batch's keys, canonically, in the host that pressed, and nothing else")
    func leaseOpensItsBatchAndNothingElse() async throws {
        let gate = gate()
        let raw = "com.knollsoft.Rectangle:_NS:123", canonical = SectionLayoutRecord.key(raw)
        try #require(canonical != raw)
        RevealLockFixture.assign([Self.key: .hidden, canonical: .hidden, Self.other: .hidden], in: defaults)
        let revisions = { [gate.screeningRevision, gate.securityGeneration, gate.swapRelockRevision] }, before = revisions()
        let lease = try #require(mint([Self.key, raw], on: gate))
        #expect(revisions() == before, "no screening, security or swap revision moves")

        #expect(lease.keys == [SectionLayoutRecord.key(Self.key), canonical] && lease.host == hostA, "canonical keys (M9a)")
        #expect(gate.isCaptureLeased(Self.key) && gate.isCaptureLeased(raw), "read by its canonical key (M9b)")
        #expect(gate.isCaptureLeased(Self.key, by: lease))
        #expect(!gate.isCaptureLeased(Self.other), "an item of the section not in the batch")

        #expect(gate.isLocked(.hidden) && gate.lockedSections == [.hidden, .alwaysHidden], "the global lock stays")
        #expect(gate.isScreened(Self.key) && gate.needsItemGrant(Self.key) && !gate.isOpenedItem(SectionLayoutRecord.key(Self.key)))
        #expect(!gate.lockedSections(revealing: .hidden).isEmpty && gate.immediateSwapAuthorization() == nil)
        #expect(gate.sectionGrants.isEmpty && gate.commitGate.snapshot().sectionGrants.isEmpty, "the press and plan mirror holds nothing")
        #expect(!gate.admits(revealing: .hidden, origin: .gesture) { /* Not run. */ })
        #expect(!RevealLockPresentationScope.$activeID.withValue(nil) { gate.allowsMove([Self.key], to: .visible) })
        #expect(gate.isLocked(.hidden, for: hostB) && gate.isScreened(Self.key, for: hostB), "B, open with no grant, stays locked")
        #expect(!MenuBarItemImageCache.mayPublishOpened(CaptureWorld.makeItem("FX", x: 1000, windowID: 501, owner: "com.fx"), by: gate))
        gate.endCaptureLease(lease.id)
        #expect(revisions() == before)
        try #require(mint(on: gate) != nil)
        script.outcomes = [.cancelled]
        #expect(await gate.admitItemPress(Self.key, origin: .request, isConcealed: true) == nil && script.asked == 1, "a press still asks (M52)")
    }

    enum Refusal: CaseIterable, Sendable {
        case settingsProcess, terminating, secondLease, reopened, onlyB, appLevel, nothingToLease
    }

    @Test("A mint is refused, storing nothing, in each case the lease can't cover", arguments: Refusal.allCases)
    func mintRefusals(_ refusal: Refusal) throws {
        let assignment = refusal == .appLevel ? [Self.key: MenuBarSectionName.hidden, Self.sibling: .alwaysHidden] : [Self.key: .hidden]
        let gate = gate(assignment, granting: refusal == .onlyB ? [] : [.hidden])
        let calls = countingHook(gate)
        let host = try #require(RevealGate.CaptureHost.pressing(hostA, in: gate))
        var ids = [Self.key], isSettings = false
        switch refusal {
        case .settingsProcess: isSettings = true
        case .terminating: gate.markTerminating()
        case .secondLease: try #require(mint(on: gate) != nil)
        case .reopened:
            gate.presentationClosed(hostA)
            gate.presentationOpened(hostA)
            grant([.hidden], in: hostA, on: gate)
            #expect(mint(on: gate) != nil, "the new opening's press is leased")
            gate.endCaptureLease(gate.presentations.captureLease?.id ?? 0)
        case .onlyB: grant([.hidden], in: hostB, on: gate)
        case .appLevel: break
        case .nothingToLease: ids = [Self.shown]
        }
        let before = (gate.presentations.captureLease, calls())
        #expect(gate.beginCaptureLease(ids, for: host, isSettingsProcess: isSettings) == nil)
        #expect(gate.presentations.captureLease == before.0 && calls() == before.1, "nothing stored, no hook")
    }

    /// An attached controller's record held (#474), or no controller and a saved record that can't be read.
    enum Hold: CaseIterable, Sendable {
        case controller, unread
    }

    @Test("While any lock is on, a held record fails a stored lease's read, refuses a mint and covers nothing", arguments: Hold.allCases)
    func heldRecord(_ hold: Hold) throws {
        let gate = gate([Self.key: .hidden, Self.shown: .visible], granting: [.hidden, .alwaysHidden])
        let appState = hold == .controller ? AppState() : nil
        let controller = appState.map { appState in
            let controller = RebrabSectionController(context: nil, hider: StandInMergeHider(), defaults: defaults, ownBundleIDs: [])
            appState.menuBarManager.sectionController = controller
            appState.menuBarManager.revealGate = gate
            gate.attach(appState.menuBarManager)
            return controller
        }
        let lease = try #require(mint(on: gate))
        if let controller {
            controller.recordHold = .init(state: .unreadable, savedOrderAtLaunch: [:])
        } else {
            defaults.set(Data("unreadable".utf8), forKey: SectionLayoutRecord.defaultsKey)
        }
        #expect(gate.presentations.captureLease == lease && !gate.isCaptureLeased(Self.key), "the read fails (M8a)")
        gate.endCaptureLease(lease.id)
        #expect(mint(on: gate) == nil, "and a new mint is refused")
        #expect(gate.captureCoverage(of: Self.unassigned, in: hostA) == nil, "an uncovered owner's key too (M8b, M8d)")
        #expect(!gate.isCapturable(Self.unassigned, in: hostA))
        gate.installSectionGrants(gate.grant(), for: [.hidden, .alwaysHidden])
        #expect(gate.isCapturable(Self.unassigned, in: hostA), "with no lock on, nothing needs covering (F8, M8c)")
    }

    @Test("Openings start at 1, so a press with no opening carries 0, which every check refuses (F12)")
    func openingZeroIsRefused() throws {
        let store = RevealLockPresentations()
        store.open(hostA)
        #expect(store.opening(of: hostA) == 1, "M50a")
        let gate = gate()
        let late = UUID()
        #expect(RevealGate.CaptureHost.pressing(nil, in: gate) == nil)
        let host = try #require(RevealGate.CaptureHost.pressing(late, in: gate), "M50b")
        #expect(host.opening == 0 && !gate.isPressing(host))
        gate.presentationOpened(late)
        grant([.hidden], in: late, on: gate)
        #expect(!gate.isPressing(host) && gate.beginCaptureLease([Self.key], for: host, isSettingsProcess: false) == nil)
    }

    // MARK: W2, how it ends

    @Test("The mint re-plans once and wakes at the cap, the earliest deadline the gate holds")
    func mintWakesAtTheCap() async throws {
        let gate = gate()
        let calls = countingHook(gate)
        try #require(mint(on: gate) != nil)
        await RevealLockFixture.yield { clock.waits.count == 1 }
        #expect(clock.waits.last == Self.cap, "M12, M13")
        #expect(calls() == 1, "M14")
    }

    enum End: CaseIterable, Sendable {
        case batch, partialRelock, relock, hardRelock, lockOn, zen, close, hostExpiry, cap, reunlock, newSection
    }

    @Test("A lease ends, re-planning once, with its batch and with any change to its host's grants", arguments: End.allCases)
    func leaseEnds(_ end: End) throws {
        let gate = gate(granting: end == .partialRelock ? [.hidden, .alwaysHidden] : [.hidden], lasting: end == .hostExpiry ? .seconds(5) : RevealGate.longestUnlock)
        let calls = countingHook(gate)
        let lease = try #require(mint(on: gate))
        switch end {
        case .batch: gate.endCaptureLease(lease.id)
        case .partialRelock: gate.relock(keeping: [.hidden])
        case .relock: gate.relock()
        case .hardRelock: gate.relockAndHide(because: "a test relocks")
        case .lockOn: gate.setLock(true, .hidden)
        case .zen: gate.noteZenStarted()
        case .close: gate.presentationClosed(hostA)
        case .hostExpiry, .cap:
            clock.advance(end == .cap ? Self.cap : .seconds(6))
            gate.expire()
        case .reunlock: grant([.hidden], in: hostA, on: gate)
        case .newSection: grant([.alwaysHidden], in: hostA, on: gate)
        }
        #expect(gate.presentations.captureLease == nil, "M21, M22")
        #expect(calls() == 2, "one re-plan at the mint and one at the end (M24, M25)")
    }

    enum Lapse: CaseIterable, Sendable {
        case cap, terminating, epoch, hostDeadline, globalEnd, notInBatch
    }

    @Test("The read fails at once, the lease still stored, when anything it rests on lapses", arguments: Lapse.allCases)
    func readFailsWhileStored(_ lapse: Lapse) throws {
        let gate = gate(
            [Self.key: .hidden, Self.sibling: .alwaysHidden, Self.other: .hidden],
            granting: lapse == .globalEnd ? [.hidden] : [.hidden, .alwaysHidden],
            lasting: lapse == .hostDeadline ? .seconds(5) : RevealGate.longestUnlock
        )
        if lapse == .globalEnd { gate.installSectionGrants(gate.grant(), for: [.alwaysHidden]) }
        let calls = countingHook(gate)
        let lease = try #require(mint(on: gate))
        try #require(gate.isCaptureLeased(Self.key))
        var asked = Self.key
        switch lapse {
        case .cap: clock.advance(Self.cap)
        case .terminating: gate.markTerminating()
        case .epoch: defaults.set(gate.settings.epoch + 1, forKey: RevealGate.Settings.epochKey)
        case .hostDeadline: clock.advance(.seconds(6))
        case .globalEnd: gate.relock(keeping: [.hidden])
        case .notInBatch: asked = Self.other
        }
        #expect(gate.presentations.captureLease == lease && !gate.isCaptureLeased(asked), "M7, M16, M17, M18, M19")
        gate.endCaptureLease(lease.id)
        #expect(calls() == 2)
    }

    @Test("Ends fire the hook only for a lease they end: none stored, a stale id or a second end fire nothing")
    func hookDiscipline() throws {
        let gate = gate()
        let calls = countingHook(gate)
        gate.endCaptureLease(7)
        gate.presentationClosed(hostB)
        #expect(calls() == 0)
        let first = try #require(mint(on: gate))
        gate.presentations.clear()
        gate.endCaptureLease(first.id)
        #expect(calls() == 2, "the clear ends it; the batch's end then does nothing")

        grant([.hidden], in: hostA, on: gate)
        let second = try #require(mint(on: gate))
        gate.endCaptureLease(first.id)
        gate.presentationOpened(hostB)
        grant([.hidden], in: hostB, on: gate)
        #expect(gate.presentations.captureLease == second && calls() == 3, "a stale id or another host's grant ends nothing (M23)")
        #expect(!gate.isCaptureLeased(Self.key, by: first) && gate.isCaptureLeased(Self.key, by: second), "by the lease's id (M20)")
    }

    @Test("The store ends the lease before anything observing a grant change runs")
    func leaseEndsBeforeGrantObservers() throws {
        let gate = gate(), store = gate.presentations
        var endedFirst: [Bool] = []
        store.onGrantsChange = { [unowned store] in endedFirst.append(store.captureLease == nil) }
        try #require(mint(on: gate) != nil)
        gate.relock()
        #expect(endedFirst == [true], "M26")
    }

    @Test("The gate's own hook re-plans whichever controller is current when it fires")
    func productionHookReadsTheCurrentController() throws {
        let world = HeldHiddenWorld()
        let gate = gate()
        world.manager.revealGate = gate
        gate.attach(world.manager)
        let old = world.controller, before = old.refreshes
        let lease = try #require(mint(on: gate))
        #expect(old.refreshes == before + 1, "M15b")
        let replacement = RecordingSectionController()
        world.manager.sectionController = replacement
        let (oldCount, newCount) = (old.refreshes, replacement.refreshes)
        gate.endCaptureLease(lease.id)
        #expect(old.refreshes == oldCount && replacement.refreshes == newCount + 1, "M15a")
    }

    @Test("The gate's own wake-up ends the lease at the cap")
    func wakeUpEndsTheLeaseAtTheCap() async throws {
        let sleeper = ScriptedSleep()
        defer { sleeper.releaseAll() }
        var clocks = clock.clocks
        clocks.sleep = { _ in await sleeper.sleep() }
        RevealLockFixture.assign([Self.key: .hidden], in: defaults)
        let settings = RevealGate.Settings(defaults: defaults)
        settings.setLocks(true, .hidden)
        let gate = RevealGate(evaluator: script.evaluator, defaults: defaults, clocks: clocks, observesSystem: false)
        gate.notify = { _ in /* No HUD. */ }
        gate.presentationOpened(hostA)
        grant([.hidden], in: hostA, on: gate)
        let calls = countingHook(gate)
        try #require(mint(on: gate) != nil)
        await RevealLockFixture.yield { sleeper.pending == 1 }
        clock.advance(Self.cap)
        sleeper.releaseOldest()
        await RevealLockFixture.yield { gate.presentations.captureLease == nil }
        #expect(gate.presentations.captureLease == nil && calls() == 2, "M11, M22")
        gate.clearAllGrants()
    }

    /// W8: the crop has no budget, and a poll can overshoot; a crop past the cap fails closed at commit.
    @Test("The cap outlasts a batch's settle budgets, spent twice")
    func capOutlastsTheBudgets() {
        let budgets = Constants.MenuBarTuning.revealCaptureSettleBudget + Constants.MenuBarTuning.layoutPrewarmRenderSettle
            + Constants.MenuBarTuning.revealCapturePixelSettleBudget
        #expect(Self.cap >= budgets * 2, "M53")
    }
}

/// A sleep the test releases one call at a time, keyed per call; a cancelled one returns at once.
@MainActor
final class ScriptedSleep {
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    var pending: Int { waiting.count }

    func sleep() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { waiting.append((id, continuation)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.release(id) }
        }
    }

    func release(_ id: UUID) {
        waiting.firstIndex { $0.id == id }.map { waiting.remove(at: $0).continuation.resume() }
    }

    func releaseOldest() { waiting.first.map { release($0.id) } }
    func releaseAll() { waiting.map(\.id).forEach(release) }
}
