//
//  ResilienceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

// MARK: - Doubles

@MainActor
private final class PlainHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    func userWantsHidden(_: Set<String>) { /* Not asked here. */ }
    func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
        .applied(plan)
    }
}

@MainActor
private final class PlainContext: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    func isMenuOpen(forItem _: String) async -> Bool {
        false
    }

    func hidingDidChange() { /* Nothing follows. */ }
    func revealWillStart(alreadyRevealed _: Bool) { /* Nothing follows. */ }
    func restoreOrder(revealing _: MenuBarSectionName) async { /* Nothing follows. */ }
    func orderDidCommit() { /* Nothing follows. */ }
}

private func item(_ bundle: String, _ title: String, x: CGFloat = 100) -> MenuBarItem {
    MenuBarItem(
        tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
        windowID: CGWindowID(abs(x)) + 1,
        ownerPID: 100,
        sourcePID: 200,
        bounds: CGRect(x: x, y: 0, width: 24, height: 24),
        title: title,
        isOnScreen: true
    )
}

/// A throwaway defaults suite, removed when the test ends.
private final class ResilienceDefaults {
    let name = "ResilienceTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: name))
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}

/// An assertion whose activations wait until the test lets them finish, so a reapply can be in flight.
@MainActor
private final class HeldAssessment: AssessmentControlling {
    private(set) var isActive = false
    private(set) var activations = 0
    var holds = true
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func activate(allowedBundleIDs _: [String], systemItems _: [AssessmentSystemItem], timeout _: TimeInterval) async throws {
        if holds { await withCheckedContinuation { waiting.append($0) } }
        activations += 1
        isActive = true
    }

    func invalidate() {
        isActive = false
    }

    func release() {
        holds = false
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }
}

// MARK: - MenuBarAgent restarts

@MainActor
@Suite("MenuBarAgent restarts")
struct MenuBarAgentRestartTests {
    @Test("A PID that wasn't there before is a restart; overlapping processes count once and the gap counts for nothing")
    func detector() {
        var detector = AgentProcessDetector()
        let reads: [Set<pid_t>] = [[100], [100], [100, 101], [101], [], [102]]
        #expect(reads.map { detector.observe($0) } == [false, false, true, false, false, true],
                "a new agent beside the old one counts once; the old one leaving and the gap count for nothing")
        var startedWithNone = AgentProcessDetector()
        let fromNone = [[], [200]].map { startedWithNone.observe($0) }
        #expect(fromNone == [false, true], "the first agent after a start with none")
    }

    @Test("The watcher calls back once for each restart")
    func watcherCallsBack() {
        let pids = FixtureState<Set<pid_t>>([100])
        var restarts = 0
        let watcher = MenuBarAgentRestartWatcher(agentPIDs: { pids.value }, onRestart: { restarts += 1 })
        watcher.start()
        defer { watcher.stop() }
        #expect(watcher.isWatching)
        watcher.noteRunningApplicationsChanged()
        pids.value = []
        watcher.noteRunningApplicationsChanged()
        pids.value = [101]
        watcher.noteRunningApplicationsChanged()
        watcher.noteRunningApplicationsChanged()
        #expect(restarts == 1, "Tools › Restart Menu Bar… or launchd brought up one new agent")
    }

    @Test("A restart between the first read and the observer's start is still seen")
    func restartDuringStart() {
        var reads = 0, restarts = 0
        let watcher = MenuBarAgentRestartWatcher(agentPIDs: {
            reads += 1
            return reads == 1 ? [100] : [200]
        }, onRestart: { restarts += 1 })
        watcher.start()
        defer { watcher.stop() }
        #expect(restarts == 1)
    }

    @Test("A restart installs the assertion again even though the allowance is unchanged")
    func reinstallActivatesAgain() async throws {
        let assessment = HeldAssessment()
        assessment.holds = false
        let hider = StandardAllowListHider(assessment: assessment)
        hider.runningBundleIDs = { ["com.example.shown", "com.example.hidden"] }
        hider.allRunningBundleIDs = { ["com.example.shown", "com.example.hidden"] }
        defer { hider.stop() }
        try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        #expect(assessment.activations == 1, "an unchanged allowance isn't activated again on its own")
        try await hider.reinstall()
        #expect(assessment.activations == 2, "the new agent gets the assertion again")
    }

    @Test("A reapply already running when the restart is noticed doesn't stand in for the new assertion")
    func reinstallAfterInFlightReapply() async throws {
        let assessment = HeldAssessment()
        let hider = StandardAllowListHider(assessment: assessment)
        hider.runningBundleIDs = { ["com.example.shown", "com.example.hidden"] }
        hider.allRunningBundleIDs = { ["com.example.shown", "com.example.hidden"] }
        defer { hider.stop() }
        let first = Task { @MainActor in try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: []) }
        for _ in 0 ..< 5 { await Task.yield() }
        let reinstall = Task { @MainActor in try await hider.reinstall() }
        for _ in 0 ..< 5 { await Task.yield() }
        assessment.release()
        try await first.value
        #expect(try await reinstall.value)
        #expect(assessment.activations == 2, "the reapply in flight, then one more for the new agent")
    }

    @Test("With nothing hidden, a restart installs nothing")
    func reinstallWithNothingHidden() async throws {
        let assessment = HeldAssessment()
        assessment.holds = false
        let hider = StandardAllowListHider(assessment: assessment)
        hider.runningBundleIDs = { ["com.example.shown"] }
        hider.allRunningBundleIDs = { ["com.example.shown"] }
        try await hider.reinstall()
        #expect(assessment.activations == 0)
    }
}

// MARK: - Drift correction, the decisions

@Suite("Drift correction")
struct DriftCorrectionTests {
    @Test("The bar in the recorded order is no drift, whatever is missing from it or new on it")
    func noDrift() {
        #expect(DriftCorrection.misplaced(recorded: ["a:A", "b:B", "c:C"], drawn: ["a:A", "b:B", "c:C"]) == nil)
        #expect(DriftCorrection.misplaced(recorded: ["a:A", "b:B", "c:C"], drawn: ["b:B", "c:C"]) == nil, "a pushed into the overflow")
        #expect(DriftCorrection.misplaced(recorded: ["a:A", "b:B", "c:C"], drawn: ["x:X", "a:A", "b:B", "y:Y", "c:C"]) == nil)
        #expect(DriftCorrection.misplaced(recorded: ["a:A"], drawn: ["a:A"]) == nil)
    }

    @Test("A moved item is the only one written back", arguments: [
        (["a:A", "b:B", "c:C", "d:D"], ["b:B", "c:C", "a:A", "d:D"], 1),
        (["a:A", "b:B", "c:C", "d:D"], ["a:A", "d:D", "b:B", "c:C"], 1),
        (["a:A", "b:B", "c:C", "d:D"], ["d:D", "c:C", "b:B", "a:A"], 3),
    ])
    func fewestMoved(recorded: [String], drawn: [String], count: Int) throws {
        let misplaced = try #require(DriftCorrection.misplaced(recorded: recorded, drawn: drawn))
        #expect(misplaced.count == count)
        let kept = drawn.filter { !misplaced.contains($0) }
        #expect(kept == recorded.filter(kept.contains), "what stays is in recorded order")
    }

    @MainActor
    @Test("The drawn order is read off one bar by leading edge, without control items, Apple's items or parked items")
    func drawnOrder() throws {
        let display = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
        let a = item("com.example.a", "A", x: 300), b = item("com.example.b", "B", x: 100)
        let parked = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.c"), title: "C", instanceIndex: 0), windowID: 60, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: -1, y: 0, width: 24, height: 24), title: "C", isOnScreen: true
        )
        let wifi = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "WiFi", instanceIndex: 0), windowID: 50, ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: 200, y: 0, width: 24, height: 24), title: "WiFi", isOnScreen: true
        )
        let recorded = [a, b, parked, wifi].map(\.uniqueIdentifier)
        #expect(DriftCorrection.drawnOrder(of: [a, wifi, parked, b], recorded: recorded, displays: display) == [b.canonicalIdentifier, a.canonicalIdentifier])
        // A display left of the main one has negative x; its bar is still one bar.
        let left = [CGRect(x: -1440, y: 0, width: 1440, height: 900)]
        let la = item("com.example.a", "A", x: -300), lb = item("com.example.b", "B", x: -500)
        #expect(DriftCorrection.drawnOrder(of: [la, lb], recorded: recorded, displays: left) == [lb.canonicalIdentifier, la.canonicalIdentifier])
        // Frames from two bars share no x axis: no order is read.
        let two = display + [CGRect(x: 1512, y: 0, width: 1920, height: 1080)]
        let far = item("com.example.b", "B", x: 1700)
        #expect(DriftCorrection.drawnOrder(of: [a, far], recorded: recorded, displays: two) == nil)
    }

    @Test("Only a change away from an agreeing bar is drift; a bar that already disagrees, or an unknown one, isn't")
    func baseline() {
        let recorded = ["a:A", "b:B", "c:C"]
        var baseline = DriftCorrection.Baseline()
        let looks = [["b:B", "a:A", "c:C"], ["a:A", "b:B", "c:C"], ["b:B", "a:A", "c:C"]]
        let answers = looks.map { baseline.observe(order: $0, recorded: recorded) }
        #expect(answers.map { $0?.count } == [nil, nil, 1], "a record the bar never matched isn't imposed; moving away from an agreeing bar is")
        baseline.forget()
        let afterForget = baseline.observe(order: ["b:B", "a:A"], recorded: recorded)
        #expect(afterForget == nil, "after a closed gate the bar must agree again first")
    }

    @Test("An empty or one-item read is no look: it forgets the baseline rather than taking one")
    func emptyReadIsNoAgreement() {
        let recorded = ["a:A", "b:B", "c:C"]
        var baseline = DriftCorrection.Baseline()
        _ = baseline.observe(order: recorded, recorded: recorded)
        #expect(baseline.hasAgreed)
        for read in [[], ["a:A"]] {
            var fresh = baseline
            let answer = fresh.observe(order: read, recorded: recorded)
            #expect(answer == nil)
            #expect(!fresh.hasAgreed, "\(read)")
            let next = fresh.observe(order: ["b:B", "a:A", "c:C"], recorded: recorded)
            #expect(next == nil, "a disagreeing bar after it isn't drift")
        }
    }

    @Test("An item that wasn't drawn when the bar agreed is never drift, wherever it appears")
    func newcomerIsNoDrift() {
        let recorded = ["a:A", "b:B", "c:C", "d:D"]
        var baseline = DriftCorrection.Baseline()
        _ = baseline.observe(order: ["a:A", "b:B", "c:C"], recorded: recorded)
        let arrived = baseline.observe(order: ["d:D", "a:A", "b:B", "c:C"], recorded: recorded)
        #expect(arrived == nil)
        let moved = baseline.observe(order: ["d:D", "b:B", "a:A", "c:C"], recorded: recorded)
        #expect(moved?.count == 1, "a known item moving still is")
        #expect(moved?.contains("d:D") == false)
    }

    @Test("A table renumbered in the same order has the same ranks; a move doesn't")
    func ranks() {
        let table = ["status:a::A": 300.0, "status:b::B": 200, "status:c::C": 100]
        #expect(DriftCorrection.ranks(of: table) == DriftCorrection.ranks(of: table.mapValues { $0 * 2 + 7 }))
        var moved = table
        moved["status:c::C"] = 250
        #expect(DriftCorrection.ranks(of: table) != DriftCorrection.ranks(of: moved))
    }

    @Test("Of two runs as long, the item whose table value changed is the one taken for moved", arguments: [
        // C moved left past B: its value changed.
        (["status:c::C": 250.0, "status:b::B": 200.0], "c:C"),
        // B moved right past C: its value changed.
        (["status:c::C": 100.0, "status:b::B": 150.0], "b:B"),
    ])
    func tieKeepsTheItemThatStayed(values: [String: Double], moved: String) {
        let base = DriftCorrection.Look(sequence: ["a:A", "b:B", "c:C"], members: ["a:A", "b:B", "c:C"], values: ["a:A": 300, "b:B": 200, "c:C": 100])
        let byItem = Dictionary(uniqueKeysWithValues: values.map { (String($0.key.dropFirst("status:".count).replacingOccurrences(of: "::", with: ":")), $0.value) })
        let now = DriftCorrection.Look(sequence: ["a:A", "c:C", "b:B"], members: ["a:A", "c:C", "b:B"], values: byItem.merging(["a:A": 300]) { $1 })
        #expect(DriftCorrection.moved(from: base, to: now) == [moved])
    }

    @MainActor
    @Test("A moved item goes back beside its neighbour from the agreeing look, Apple's and unrecorded ones included")
    func correctedOrderUsesTheAgreeingLook() throws {
        let display = [CGRect(x: 0, y: 0, width: 1728, height: 1117)]
        // The agreeing look: A, U1, U2 (unrecorded), B. B then moved to the front.
        let names = ["b", "a", "u1", "u2"]
        let drawn = names.enumerated().map { item("com.example.\($1)", $1.uppercased(), x: 1000 + CGFloat($0) * 37) }
        let ids = Dictionary(uniqueKeysWithValues: zip(names, drawn))
        let seq = { (keys: [String]) in keys.compactMap { ids[$0]?.canonicalIdentifier } }
        let base = DriftCorrection.Look(sequence: seq(["a", "u1", "u2", "b"]), members: seq(["a", "b"]), values: [:])
        let moved = try #require(ids["b"]?.canonicalIdentifier)
        let correction = DriftCorrection.correctedOrder(of: drawn, base: base, moved: [moved], displays: display)
        #expect(correction?.order == ["a", "u1", "u2", "b"].compactMap { ids[$0]?.uniqueIdentifier }, "B after U2, not after A")
        #expect(correction?.anchors[moved] == DriftCorrection.Anchor(identifier: seq(["u2"])[0], isBefore: true))
        // A newcomer N between A and B isn't a neighbour: B goes back after A's neighbour from the look, U2.
        let withNewcomer = drawn + [item("com.example.n", "N", x: 1200)]
        let placed = DriftCorrection.correctedOrder(of: withNewcomer, base: base, moved: [moved], displays: display)
        #expect(placed?.order == ["a", "u1", "u2", "b"].compactMap { ids[$0]?.uniqueIdentifier } + [withNewcomer[4].uniqueIdentifier])
        // No neighbour from the look left on the bar: nothing to put it back beside.
        let alone = DriftCorrection.Look(sequence: seq(["b"]) + ["gone:X"], members: seq(["b"]), values: [:])
        #expect(DriftCorrection.correctedOrder(of: drawn, base: alone, moved: [moved], displays: display) == nil)
    }

    @Test("Drift correction's own layout reason writes positions only, as an automatic pass")
    func driftReason() {
        let reason = LayoutChangeReason.driftCorrection
        #expect(reason.permitsOrderEnforcement && reason.isPositionWriteOnly)
        #expect(!reason.isUserInitiated && !reason.isAuthoredEdit && !reason.permitsMoveInManualArrangement)
    }

    @MainActor
    @Test("Two items with one identifier make no look: they can't be told apart")
    func repeatedIdentifier() {
        let display = [CGRect(x: 0, y: 0, width: 1728, height: 1117)]
        let first = item("com.example.a", "A", x: 1000), second = item("com.example.a", "A", x: 1040)
        #expect(DriftCorrection.look(of: [first, second], recorded: [first.uniqueIdentifier], displays: display) == nil)
    }

    @MainActor
    @Test("The write carries out the plan: same key and owner, same anchor, no neighbour from outside the agreeing look")
    func planRefusals() {
        let a = item("com.example.a", "A", x: 1000), b = item("com.example.b", "B", x: 1030), x = item("com.example.x", "X", x: 1015)
        var scope = DriftCorrectionScope.Scope(identifiers: [b.canonicalIdentifier], keys: ["status:b::B"])
        scope.plan = [b.canonicalIdentifier: .init(
            key: "status:b::B", owner: b.sourcePID ?? b.ownerPID, anchor: .init(identifier: a.canonicalIdentifier, isBefore: true), agreedValue: 200
        )]
        scope.agreeing = [a.canonicalIdentifier, b.canonicalIdentifier]
        let key = { (item: MenuBarItem) -> String? in item.title == "B" ? "status:b::B" : "status:\(item.title ?? "")" }
        #expect(DriftCorrectionScope.refusal(of: scope, desired: [a, b], keyOf: key) == nil, "the plan, as prepared")
        #expect(DriftCorrectionScope.refusal(of: scope, desired: [a, x, b], keyOf: key) != nil, "a late arrival between A and B")
        #expect(DriftCorrectionScope.refusal(of: scope, desired: [a, b, x], keyOf: key) != nil, "B next to an item the agreeing bar didn't have")
        #expect(DriftCorrectionScope.refusal(of: scope, desired: [a, b], keyOf: { $0.title == "B" ? "status:b::Item-1" : nil }) != nil, "a sibling took B's key")
        scope.mayWriteNow = { false }
        #expect(DriftCorrectionScope.refusal(of: scope, desired: [a, b], keyOf: key) != nil, "user work came in")
        // On the projected result (S2): B beside A, both from the agreeing look; X, which first appeared in the write's walk, isn't.
        #expect(DriftCorrectionScope.projectionRefusal(of: scope, order: [a, b].map(\.canonicalIdentifier)) == nil)
        #expect(DriftCorrectionScope.projectionRefusal(of: scope, order: [a, x, b].map(\.canonicalIdentifier)) != nil, "X between them")
        #expect(DriftCorrectionScope.projectionRefusal(of: scope, order: [a, b, x].map(\.canonicalIdentifier)) != nil, "X beside B")
        #expect(DriftCorrectionScope.projectionRefusal(of: scope, order: [b, a].map(\.canonicalIdentifier)) != nil, "the anchor on the wrong side")
    }

    @MainActor
    @Test("Under drift correction a change to any key outside the scope, a divider of Rebrab's own included, is refused (R3)")
    func noKeyOutsideTheScope() throws {
        let own = try #require(OrderWriteOrigin.ownLocation)
        let divider = ItemKey.status(location: own, name: "Thaw.ControlItem.Hidden")
        let scope = DriftCorrectionScope.Scope(identifiers: ["com.example.c:C"], keys: ["status:com.example.c::C"])
        let moveC = PositionChange(key: ItemKey("status:com.example.c::C"), from: 100, to: 250)
        #expect(DriftCorrectionScope.changesOutsideScope([moveC], scope: scope) == nil)
        let respace = PositionChange(key: divider, from: 299.5, to: 299)
        #expect(DriftCorrectionScope.changesOutsideScope([moveC, respace], scope: scope) != nil, "a fallback respace moving the divider")
        #expect(!OrderWriteOrigin.mayWrite(divider.rawValue, isExplicit: false, ownLocation: own, drift: scope), "and the writer refuses it too (MB-SEC-037)")
    }

    @Test("An unplaceable drawn item stops a correction only where the moved item would land (R2)")
    func unplacedOnlyBesideTheAnchor() {
        var scope = DriftCorrectionScope.Scope(identifiers: ["b:B"], keys: ["status:b::B"])
        scope.plan = ["b:B": .init(key: "status:b::B", owner: 1, anchor: .init(identifier: "a:A", isBefore: true), agreedValue: 1)]
        #expect(DriftCorrectionScope.unplacedBesideAnchor(scope, bar: ["a:A", "x:X", "c:C", "b:B"], unplaced: ["x:X"]) != nil, "X right after A")
        #expect(DriftCorrectionScope.unplacedBesideAnchor(scope, bar: ["x:X", "a:A", "c:C", "b:B"], unplaced: ["x:X"]) == nil, "X before A")
        #expect(DriftCorrectionScope.unplacedBesideAnchor(scope, bar: ["a:A", "b:B", "x:X"], unplaced: ["x:X"]) != nil, "X right after A once B leaves")
        #expect(DriftCorrectionScope.unplacedBesideAnchor(scope, bar: ["a:A", "c:C", "x:X"], unplaced: []) == nil)
    }

    @Test("Drift correction never restores the structural control order, so it writes no divider (S3)")
    func noDividerUnderDrift() {
        #expect(MenuBarItemManager.restoresStructuralControlOrder(section: .visible, reason: .arrivalRestore))
        #expect(!MenuBarItemManager.restoresStructuralControlOrder(section: .visible, reason: .driftCorrection))
        #expect(!MenuBarItemManager.restoresStructuralControlOrder(section: .hidden, reason: .arrivalRestore))
    }

    @Test("Each gate closes correction")
    func gates() {
        #expect(DriftCorrection.Eligibility().allowsCorrection)
        let closed: [WritableKeyPath<DriftCorrection.Eligibility, Bool>] = [
            \.isRevealed, \.isUserDragging, \.dragNotYetMirrored, \.editOrMoveInFlight, \.isSettling, \.arrangementIsManual,
            \.isScreenLocked, \.idleWorkPaused, \.agentRestarting, \.barHidden,
        ]
        for gate in closed {
            var eligibility = DriftCorrection.Eligibility()
            eligibility[keyPath: gate] = true
            #expect(!eligibility.allowsCorrection)
        }
        #expect(!DriftCorrection.Eligibility(canWriteTable: false).allowsCorrection)
    }

    @Test("Attempts count per item: two items taking turns still give up, and only corrections that wrote count")
    func attempts() {
        var attempts = DriftCorrection.Attempts()
        let start = ContinuousClock.now
        var allowed: [Bool] = []
        for (offset, item) in ["a:A", "b:B", "a:A", "b:B", "a:A"].enumerated() {
            allowed.append(attempts.allows([item], at: start + .seconds(offset)))
            attempts.record([item], at: start + .seconds(offset))
        }
        #expect(allowed == [true, true, true, true, true])
        let afterThree = [["a:A"], ["a:A", "c:C"], ["b:B"]].map { attempts.allows(Set($0), at: start + .seconds(10)) }
        #expect(afterThree == [false, false, true], "A was corrected three times, so neither it nor a correction including it runs")
        let later = attempts.allows(["a:A"], at: start + .seconds(11 * 60))
        #expect(later, "attempts older than the window are forgotten")
    }
}

// MARK: - Drift correction, the corrector

@MainActor
@Suite("The drift corrector", .serialized)
struct DriftCorrectorTests {
    private final class Bar {
        var items: [MenuBarItem]
        var recorded: [String]
        var eligibility = DriftCorrection.Eligibility()
        var shouldRun = true
        var table: [String: Double] = [:]
        /// What a walk answers in place of the items; nil keeps the items.
        var read: [MenuBarItem]??
        var dragEnd: ContinuousClock.Instant?
        var writes: [(order: [String], scope: DriftCorrectionScope.Scope)] = []
        /// False for a pass that wrote nothing, as when a fixed key is in the way, answering writeResult.
        var writesKeys = true
        var writeResult = DriftCorrector.WriteResult.unchanged
        /// The lane or the budget turns every pass away.
        var refuses = false
        /// A walk suspends, as a real one does, so a second tick can come while it runs.
        var yieldsOnRead = false
        var userWorkWaiting = false
        /// Called after prepare, right before the store would write.
        var beforeStore: () -> Void = { /* Nothing changes. */ }
        /// The table reads as unreadable.
        var tableUnreadable = false
        /// Titles whose items all resolve to one key.
        var sharedKeyTitles: Set<String> = []
        var duringDebounce: () -> Void = { /* Nothing changes. */ }
        /// Called after each walk with its number.
        var afterRead: (Int) -> Void = { _ in /* Nothing changes. */ }
        var reads = 0
        /// The corrector's IdleGate subscription.
        var idleGate: ((Bool) -> Void)?

        init(_ names: [String]) {
            items = names.enumerated().map { item("com.example.\($1)", $1.uppercased(), x: 100 + CGFloat($0) * 30) }
            recorded = items.map(\.uniqueIdentifier)
            items.forEach { table[Self.key($0)] = 2000 - $0.bounds.minX }
        }

        static func key(_ item: MenuBarItem) -> String {
            "status:\(item.tag.namespace)::\(item.title ?? "")"
        }

        /// Moves an item as a table write does: its value changes too (higher is further left).
        func move(_ name: String, toX x: CGFloat) {
            let moved = item("com.example.\(name)", name.uppercased(), x: x)
            if let index = items.firstIndex(where: { $0.title == name.uppercased() }) {
                items[index] = moved
            } else {
                items.append(moved)
            }
            table[Self.key(moved)] = 2000 - x
        }

        /// MenuBarAgent rewriting the values after a layout, keeping their order.
        func renumber() {
            table = table.mapValues { $0 + 0.5 }
        }
    }

    private func corrector(_ bar: Bar) -> DriftCorrector {
        let corrector = DriftCorrector(environment: .init(
            shouldRun: { bar.shouldRun },
            eligibility: { bar.eligibility },
            tableValues: { bar.tableUnreadable ? nil : bar.table },
            readDrawn: {
                bar.reads += 1
                if bar.yieldsOnRead { await Task.yield() }
                bar.afterRead(bar.reads)
                return bar.read ?? bar.items
            },
            userWorkIsWaiting: { bar.userWorkWaiting },
            recordedVisible: { bar.recorded },
            lastUserDragEnd: { bar.dragEnd },
            keys: { items, _ in
                Dictionary(items.map { ($0.canonicalIdentifier, bar.sharedKeyTitles.contains($0.title ?? "") ? "status:shared::Shared" : Bar.key($0)) }, uniquingKeysWith: { first, _ in first })
            },
            write: { prepare in
                guard !bar.refuses else { return .refused }
                guard let prepared = await prepare() else { return .unchanged }
                bar.beforeStore()
                // As the store does, right before it writes (DriftCorrectionScope.refusal).
                guard prepared.scope.mayWriteNow?() != false else { return .unchanged }
                guard bar.writesKeys else { return bar.writeResult }
                bar.writes.append(prepared)
                return .wrote
            },
            sleep: { duration in
                if duration == DriftCorrection.debounce { bar.duringDebounce() }
            },
            schedule: { _ in AnyCancellable { /* The test drives the ticks. */ } },
            observeIdleGate: { handler in
                bar.idleGate = handler
                return AnyCancellable { bar.idleGate = nil }
            }
        ))
        // Started as the session starts it; the ticks are the test's own calls.
        corrector.updateRunning()
        return corrector
    }

    @Test("IdleGate closing during the debounce calls the correction off; stopping ends the subscription")
    func idleGateCallsOff() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        corrector.updateRunning()
        #expect(bar.idleGate != nil)
        await corrector.check()
        bar.move("a", toX: 175)
        bar.duringDebounce = { bar.idleGate?(false) }
        await corrector.check()
        #expect(bar.writes.isEmpty)
        #expect(!corrector.baseline.hasAgreed, "the baseline is forgotten")
        corrector.stop()
        #expect(bar.idleGate == nil)
    }

    @Test("Organize's undo puts the bar out of the recorded order on purpose; calling the corrector off keeps it (MB-SEC-038)")
    func callOffAfterOrganizeUndo() async {
        // Control: without the call-off, the same move is corrected.
        let control = Bar(["a", "b", "c"])
        let corrected = corrector(control)
        await corrected.check()
        control.move("a", toX: 175)
        await corrected.check()
        #expect(!control.writes.isEmpty)

        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 175)
        // As OrganizeRun.undo does once its rollback has written.
        corrector.callOff()
        await corrector.check()
        await corrector.check()
        #expect(bar.writes.isEmpty)
        #expect(!corrector.baseline.hasAgreed)
    }

    @Test("A ⌘-drag that ends while the pass reads the bar calls it off")
    func dragDuringThePassRead() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 175)
        // Walk 2 is the look that sees the drift; walk 3 is the pass's own read, inside the lane.
        bar.afterRead = { if $0 == 3 { bar.dragEnd = .now } }
        await corrector.check()
        #expect(bar.writes.isEmpty)
    }

    @Test("With unrecorded items on the bar, the moved item goes back beside its neighbour from the agreeing look")
    func unrecordedNeighbours() async {
        // U is drawn but not recorded; B sits right of it. B moves to the front.
        let bar = Bar(["a", "u", "b", "c"])
        bar.recorded.removeAll { $0 == bar.items[1].uniqueIdentifier }
        let ids = bar.items.map(\.uniqueIdentifier)
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("b", toX: 50)
        await corrector.check()
        #expect(bar.writes.count == 1)
        #expect(bar.writes.first?.order == ids, "A, U, B, C: B right after U, as at the agreeing look, not right after A")
        #expect(bar.writes.first?.scope.identifiers == [bar.items[2].canonicalIdentifier])
    }

    @Test("A correction that would move an item it doesn't write (an unrecorded one) writes nothing")
    func movedUnrecordedItemIsLeft() async {
        // A, U (unrecorded), B, then B, U, A: no two keep their order, and B's value alone is unchanged, so B is
        // kept and U is among the moved, which drift correction can't write.
        let bar = Bar(["a", "u", "b"])
        bar.recorded.removeAll { $0 == bar.items[1].uniqueIdentifier }
        let keys = bar.items.map(Bar.key)
        let corrector = corrector(bar)
        await corrector.check()
        let valueOfB = bar.table[keys[2]]
        bar.move("b", toX: 50)
        bar.move("a", toX: 300)
        bar.table[keys[2]] = valueOfB
        bar.table[keys[1]] = 1800
        await corrector.check()
        #expect(bar.writes.isEmpty)
        #expect(corrector.lastAbandonReason?.contains("doesn't write") == true, "\(corrector.lastAbandonReason ?? "none")")
    }

    @Test("A pass the lane or the budget turns away says so, rather than that the drift went")
    func refusalHasItsOwnReason() async {
        let bar = Bar(["a", "b", "c"])
        bar.refuses = true
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 175)
        await corrector.check()
        #expect(corrector.lastAbandonReason?.contains("turned the pass away") == true, "\(corrector.lastAbandonReason ?? "none")")
    }

    @Test("A pass whose table couldn't be read back counts towards the give-up")
    func unreadableCountsAsAnAttempt() async {
        let bar = Bar(["a", "b", "c"])
        bar.writesKeys = false
        bar.writeResult = .unreadable
        let corrector = corrector(bar)
        for _ in 0 ..< 3 {
            bar.move("a", toX: 100)
            await corrector.check()
            bar.move("a", toX: 175)
            await corrector.check()
        }
        var attempts = corrector.attempts
        let allowed = attempts.allows([bar.items[0].canonicalIdentifier], at: .now)
        #expect(!allowed, "three passes that may have written")
    }

    @Test("A tick that comes while a look walks the bar skips")
    func overlappingTicks() async {
        let bar = Bar(["a", "b", "c"])
        bar.yieldsOnRead = true
        let corrector = corrector(bar)
        async let first: Void = corrector.check()
        async let second: Void = corrector.check()
        _ = await (first, second)
        #expect(corrector.walks == 1)
    }

    @Test("A corrector stopped while its look walks the bar writes nothing afterwards")
    func stoppedMidLook() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 175)
        bar.afterRead = { if $0 == 2 { corrector.stop() } }
        await corrector.check()
        #expect(bar.writes.isEmpty)
        #expect(corrector.pending == nil)
    }

    @Test("An item whose table value never changed isn't taken for moved (round 5: the four-item case)")
    func unchangedItemIsNotMoved() async {
        // The bar agrees as A B C D. A and B are rewritten to just above D, so the longest run is A B D and C, which
        // never changed, would be chosen.
        let bar = Bar(["a", "b", "c", "d"])
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 175)
        bar.move("b", toX: 180)
        await corrector.check()
        #expect(bar.writes.isEmpty)
        #expect(corrector.lastAbandonReason?.contains("the table value it had") == true, "\(corrector.lastAbandonReason ?? "none")")
    }

    @Test("An unrecorded item moving refreshes the baseline, so the item that then moves is the one written (round 5)")
    func unrecordedMoveRefreshesTheBaseline() async {
        // A, X (unrecorded), B. X moves to the front; then B moves between X and A. B is the one to write, not A.
        let bar = Bar(["a", "x", "b"])
        bar.recorded.removeAll { $0 == bar.items[1].uniqueIdentifier }
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("x", toX: 50)
        await corrector.check()
        #expect(corrector.walks == 2, "X's key is watched too")
        bar.move("b", toX: 75)
        await corrector.check()
        #expect(bar.writes.map(\.scope.identifiers) == [[bar.items[2].canonicalIdentifier]], "B, which moved; never A")
    }

    @Test("User work arriving during the pass's walk, or just before the store writes, calls the write off")
    func interruptionCallsTheWriteOff() async {
        for atStore in [false, true] {
            let bar = Bar(["a", "b", "c"])
            let corrector = corrector(bar)
            await corrector.check()
            bar.move("a", toX: 175)
            if atStore {
                bar.beforeStore = { bar.userWorkWaiting = true }
            } else {
                bar.afterRead = { if $0 == 3 { bar.userWorkWaiting = true } }
            }
            await corrector.check()
            #expect(bar.writes.isEmpty, atStore ? "just before the store" : "during the walk")
        }
    }

    @Test("A look suspended across a stop and start publishes no baseline")
    func staleLookPublishesNothing() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        bar.afterRead = { if $0 == 1 { corrector.stop(); corrector.updateRunning() } }
        await corrector.check()
        #expect(corrector.isRunning)
        #expect(!corrector.baseline.hasAgreed, "the look began before the stop")
    }

    @Test("A table that can't be read is no look and no walk; a pass that finds it so writes nothing")
    func unreadableTable() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        bar.tableUnreadable = true
        await corrector.check()
        #expect(corrector.walks == 0)
        bar.tableUnreadable = false
        await corrector.check()
        bar.move("a", toX: 175)
        bar.duringDebounce = { bar.tableUnreadable = true }
        await corrector.check()
        #expect(bar.writes.isEmpty)
        #expect(corrector.lastAbandonReason == "the order table couldn't be read")
    }

    @Test("Two moved items that resolve to one key write nothing (S5)")
    func sharedKeyWritesNothing() async {
        let bar = Bar(["a", "b", "c", "d"])
        bar.sharedKeyTitles = ["A", "B"]
        bar.table["status:shared::Shared"] = 1950
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 200)
        bar.move("b", toX: 210)
        // The shared key's value moves from left of every item to right of them: a sign A and B moved.
        bar.table["status:shared::Shared"] = 1700
        await corrector.check()
        #expect(bar.writes.isEmpty)
        #expect(corrector.lastAbandonReason?.contains("no key of its own") == true, "\(corrector.lastAbandonReason ?? "none")")
    }

    @Test("A bar that agreed and then drifted gets one write, for the drifted item only")
    func corrects() async {
        let bar = Bar(["a", "b", "c", "d"])
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 175)
        await corrector.check()
        #expect(bar.writes.count == 1)
        #expect(bar.writes.first?.order == bar.recorded)
        #expect(bar.writes.first?.scope.identifiers == [bar.items[0].canonicalIdentifier])
        #expect(bar.writes.first?.scope.keys.count == 1)
    }

    @Test("An unchanged table costs no bar walk once the bar agreed, nor does one renumbered in the same order")
    func quietBarIsNotWalked() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        await corrector.check()
        for _ in 0 ..< 5 {
            await corrector.check()
        }
        #expect(corrector.walks == 1)
        bar.renumber()
        await corrector.check()
        #expect(corrector.walks == 1, "the same ranks")
        bar.move("c", toX: 50)
        await corrector.check()
        #expect(corrector.walks == 2, "a move is walked")
    }

    @Test("A bar that disagrees is walked once, not every tick")
    func disagreeingBarIsWalkedOnce() async {
        let bar = Bar(["a", "b", "c"])
        bar.move("a", toX: 200)
        let corrector = corrector(bar)
        for _ in 0 ..< 6 {
            await corrector.check()
        }
        #expect(corrector.walks == 1)
        #expect(bar.writes.isEmpty)
    }

    @Test("An empty or failed read, then a disagreeing bar, writes nothing")
    func emptyReadThenDisagreeing() async {
        for read: [MenuBarItem]? in [nil, []] {
            let bar = Bar(["a", "b", "c"])
            let corrector = corrector(bar)
            await corrector.check()
            corrector.callOff() // as a MenuBarAgent restart does
            bar.read = .some(read)
            await corrector.check()
            bar.read = nil
            bar.move("a", toX: 200)
            await corrector.check()
            await corrector.check()
            #expect(bar.writes.isEmpty)
        }
    }

    @Test("An item absent when the bar agreed that arrives out of place is never written, even with real drift")
    func newcomerOutOfPlace() async {
        let bar = Bar(["a", "b", "c"])
        bar.recorded.append(item("com.example.d", "D").uniqueIdentifier)
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("d", toX: 10)
        await corrector.check()
        await corrector.check()
        #expect(bar.writes.isEmpty)
        bar.move("a", toX: 175)
        await corrector.check()
        #expect(bar.writes.count == 1)
        #expect(bar.writes.first?.scope.identifiers == [item("com.example.a", "A").canonicalIdentifier], "A, not D")
    }

    @Test("Nothing is walked with one recorded item, or when it shouldn't run")
    func idleWhenNothingToDo() async {
        let lone = corrector(Bar(["a"]))
        await lone.check()
        #expect(lone.walks == 0)
        let bar = Bar(["a", "b"])
        bar.shouldRun = false
        let stopped = corrector(bar)
        stopped.updateRunning()
        await stopped.check()
        #expect(stopped.walks == 0)
        #expect(!stopped.isRunning)
    }

    @Test("A bar that disagrees from the start is left as it is")
    func neverImposesAnOldOrder() async {
        let bar = Bar(["a", "b", "c"])
        bar.move("a", toX: 200)
        let corrector = corrector(bar)
        await corrector.check()
        await corrector.check()
        #expect(bar.writes.isEmpty)
    }

    @Test("A ⌘-drag between two looks, with nothing revealed, is kept")
    func dragBetweenTicksIsKept() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 175)
        bar.dragEnd = .now
        await corrector.check()
        await corrector.check()
        #expect(bar.writes.isEmpty)
    }

    @Test("A gate closing during the debounce (a profile apply, a screen lock, a drag) writes nothing")
    func gateClosingDuringDebounce() async {
        let closers: [(Bar) -> Void] = [
            { $0.eligibility.editOrMoveInFlight = true }, { $0.eligibility.isScreenLocked = true }, { $0.dragEnd = .now },
        ]
        for close in closers {
            let bar = Bar(["a", "b", "c"])
            let corrector = corrector(bar)
            await corrector.check()
            bar.move("a", toX: 175)
            bar.duringDebounce = { close(bar) }
            await corrector.check()
            #expect(bar.writes.isEmpty)
        }
    }

    @Test("A bar that went back during the debounce writes nothing")
    func driftGoneByTheWrite() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        await corrector.check()
        bar.move("a", toX: 175)
        bar.duringDebounce = { bar.move("a", toX: 100) }
        await corrector.check()
        #expect(bar.writes.isEmpty)
    }

    @Test("Passes that wrote nothing don't use up attempts; three that wrote do")
    func attemptsCountWrites() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        bar.writesKeys = false
        for _ in 0 ..< 5 {
            bar.move("a", toX: 100)
            await corrector.check()
            bar.move("a", toX: 175)
            await corrector.check()
        }
        #expect(bar.writes.isEmpty)
        bar.writesKeys = true
        for _ in 0 ..< 4 {
            bar.move("a", toX: 100)
            await corrector.check()
            bar.move("a", toX: 175)
            await corrector.check()
        }
        #expect(bar.writes.count == 3, "the fourth is let stand")
    }

    @Test("Called off, a pending correction is dropped and the bar must agree again first")
    func callOff() async {
        let bar = Bar(["a", "b", "c"])
        let corrector = corrector(bar)
        await corrector.check()
        corrector.callOff()
        bar.move("a", toX: 175)
        await corrector.check()
        #expect(bar.writes.isEmpty)
    }
}

// MARK: - The restart retry

@MainActor
@Suite("The restart retry")
struct RestartRetryTests {
    private struct Refused: Error {}

    @MainActor
    private final class Counts {
        var attempts = 0
        var failures = 0
        var slept: [Duration] = []
        var goOn = true
    }

    @Test("A refused activation is tried again after each wait until it lands")
    func retriesUntilItLands() async {
        let counts = Counts()
        await MenuBarMechanism.retrying(
            after: [.milliseconds(300), .seconds(1), .seconds(2)],
            while: { true },
            sleep: { counts.slept.append($0) },
            attempt: {
                counts.attempts += 1
                if counts.attempts < 3 { throw Refused() }
            },
            failed: { _ in counts.failures += 1 }
        )
        #expect(counts.attempts == 3)
        #expect(counts.failures == 2)
        #expect(counts.slept == [.milliseconds(300), .seconds(1)])
    }

    @Test("An attempt that lands after a failure clears the error; one that lands first time has none to clear")
    func recoveryClearsTheError() async {
        for failuresFirst in [0, 2] {
            var attempts = 0, recovered = 0
            await MenuBarMechanism.retrying(
                after: [.zero, .zero, .zero],
                while: { true },
                sleep: { _ in /* No wait in the test. */ },
                attempt: {
                    attempts += 1
                    if attempts <= failuresFirst { throw Refused() }
                },
                failed: { _ in /* Counted by attempts. */ },
                recovered: { recovered += 1 }
            )
            #expect(recovered == (failuresFirst > 0 ? 1 : 0), "after \(failuresFirst) failure(s)")
        }
    }

    @Test("A stand-down or a switch to Per-app meanwhile ends the retries")
    func stopsWhenTold() async {
        let counts = Counts()
        await MenuBarMechanism.retrying(
            after: [.seconds(1), .seconds(2)],
            while: { counts.goOn },
            sleep: { _ in counts.goOn = false },
            attempt: {
                counts.attempts += 1
                throw Refused()
            },
            failed: { _ in counts.failures += 1 }
        )
        #expect(counts.attempts == 1)
    }
}

// MARK: - The write scope

@MainActor
@Suite("Drift correction's write scope")
struct DriftWriteScopeTests {
    @Test("Inside the scope an automatic pass writes the drifted keys and no other key, Apple's included")
    func scopeWritesOnlyItsKeys() {
        let scope = DriftCorrectionScope.Scope(identifiers: ["com.example.a:A"], keys: ["status:com.example.a::A"])
        #expect(OrderWriteOrigin.mayWrite("status:com.example.a::A", isExplicit: false, ownLocation: "com.rebrab", drift: scope))
        #expect(!OrderWriteOrigin.mayWrite("status:com.example.b::B", isExplicit: false, ownLocation: "com.rebrab", drift: scope))
        #expect(!OrderWriteOrigin.mayWrite("module:WiFi", isExplicit: false, ownLocation: "com.rebrab", drift: scope))
        #expect(!OrderWriteOrigin.mayWrite("status:com.example.a::A", isExplicit: false, ownLocation: "com.rebrab", drift: nil))
        #expect(!OrderWriteOrigin.mayWrite("status:com.rebrab::Icon", isExplicit: false, ownLocation: "com.rebrab", drift: scope), "not Rebrab's own either (MB-SEC-037)")
        #expect(OrderWriteOrigin.mayWrite("status:com.rebrab::Icon", isExplicit: false, ownLocation: "com.rebrab", drift: nil))
        let a = item("com.example.a", "A"), b = item("com.example.b", "B")
        #expect(OrderWriteOrigin.mayPlan(a, isExplicit: false, ownPID: 1, drift: scope))
        #expect(OrderWriteOrigin.mayPlan(b, isExplicit: false, ownPID: 1, drift: scope), "planned as an anchor; its key stays unwritable")
        #expect(!OrderWriteOrigin.mayPlan(b, isExplicit: false, ownPID: 1, drift: nil))
    }
}

// MARK: - The session's drift pieces

/// On a scratch store: its AppState writes Defaults (the hidden sidebar panes, the failure ledger).
@MainActor
@Suite("The session's drift correction", .serialized, .scratchDefaults)
struct SessionDriftTests {
    /// A bar drawing each app's one item at x, and the overflow chevron when there is one.
    private struct Bar: BarReading {
        var apps: [String: Double]
        var chevron: Double?

        func snapshot() throws -> MenuBarSnapshot {
            var items = apps.sorted { $0.value < $1.value }.map { name, x in
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 24), ownerPID: SessionDriftTests.pid(name),
                    bundleID: "com.example.\(name)", bundlePath: "/Applications/\(name).app", executableName: name
                )
            }
            if let chevron {
                items.append(DrawnItem(kind: .overflowIndicator, frame: CGRect(x: chevron, y: 0, width: 18, height: 24), ownerPID: 1))
            }
            items.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"))
            return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: items.enumerated().map { index, item in
                var item = item
                item.childIndex = index
                return item
            })
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    private struct NoBar: BarReading {
        struct Unreadable: Error {}
        func snapshot() throws -> MenuBarSnapshot { throw Unreadable() }
        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { throw Unreadable() }
    }

    nonisolated static func pid(_ name: String) -> Int32 {
        ["a": 999_311, "b": 999_312, "c": 999_313, "d": 999_314][name] ?? 999_320
    }

    private func app(_ name: String, x: Double) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: name.uppercased(), instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 1, ownerPID: 100, sourcePID: Self.pid(name),
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
        )
    }

    private func mechanism(_ table: [String: Double], reader: some BarReading) -> (MenuBarMechanism, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SessionDriftTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: reader, requiresGrants: false
        )
        return (MenuBarMechanism(testing: control), directory)
    }

    @Test("The session's read leaves out an item macOS overflowed at a positive x, and fails closed on an empty or missing read")
    func readDrawnLeavesTheOverflowOut() async {
        let table = [
            "module:Clock": 0.0, "status:com.example.a::A": 300, "status:com.example.b::B": 250, "status:com.example.c::C": 900,
            "status:com.example.d::D": 240,
        ]
        // C sits at x 100, left of the chevron at 200: in the overflow, though its x is positive. Every item is within the
        // first 1000 points of the fixed bar the read is given (TestBar): readDrawn leaves out an item whose centre is on no
        // display, so the Mac's main display doesn't decide it.
        let (mechanism, directory) = mechanism(table, reader: Bar(apps: ["c": 100, "a": 500, "b": 530], chevron: 200))
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MechanismPositionStore(mechanism: mechanism)
        let a = app("a", x: 500), b = app("b", x: 530), c = app("c", x: 100)
        // D is concealed: walked with stale frames on the bar, but the bar doesn't draw it.
        let d = app("d", x: 560)
        let drawn = await MenuBarControlSession.readDrawn(store: store, displays: TestBar.displays) { [c, a, b, d] }
        #expect(drawn?.map(\.uniqueIdentifier) == [a, b].map(\.uniqueIdentifier), "neither the overflowed C nor the concealed D")
        let failed = await MenuBarControlSession.readDrawn(store: store, displays: TestBar.displays) { nil }
        #expect(failed == nil, "an app that didn't answer")
        let empty = await MenuBarControlSession.readDrawn(store: store, displays: TestBar.displays) { [] }
        #expect(empty == nil, "an empty walk")
        let (blind, blindDirectory) = self.mechanism(table, reader: NoBar())
        defer { try? FileManager.default.removeItem(at: blindDirectory) }
        let unread = await MenuBarControlSession.readDrawn(store: MechanismPositionStore(mechanism: blind), displays: TestBar.displays) { [a, b] }
        #expect(unread == nil, "without a bar read every item counts as overflowed")
        let away = await MenuBarControlSession.readDrawn(store: store, displays: TestBar.elsewhere) { [c, a, b, d] }
        #expect(away == nil, "the read places items by the displays it's given, not the Mac's")
    }

    @Test("The session's eligibility: no controller or state closes every write; the real one reads the app's gates")
    func eligibility() throws {
        let (mechanism, directory) = mechanism(["module:Clock": 0], reader: Bar(apps: [:]))
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(!MenuBarControlSession.driftEligibility(controller: nil, appState: nil, mechanism: mechanism).allowsCorrection)
        let scratch = try ResilienceDefaults()
        let profiles = directory.appending(path: "Profiles")
        let appState = ProfileManager.$directoryOverride.withValue(profiles) { AppState() }
        let controller = RebrabSectionController(context: PlainContext(), hider: PlainHider(), defaults: scratch.defaults, ownBundleIDs: [])
        let eligibility = MenuBarControlSession.driftEligibility(controller: controller, appState: appState, mechanism: mechanism)
        #expect(!eligibility.isRevealed)
        #expect(!eligibility.isUserDragging)
        #expect(eligibility.isScreenLocked == ScreenLock.isLocked)
        #expect(eligibility.arrangementIsManual == appState.itemManager.arrangementIsManual)
        // A New Items placement between its commit and its move stands drift correction back (MB-SEC-041), counted apart
        // from other suites'.
        ArrivalPending.$pendingCount.withValue(.init()) {
            #expect(!MenuBarControlSession.driftEligibility(controller: controller, appState: appState, mechanism: mechanism).editOrMoveInFlight)
            let token = ArrivalPlacement.beginPending()
            #expect(MenuBarControlSession.driftEligibility(controller: controller, appState: appState, mechanism: mechanism).editOrMoveInFlight)
            token.end()
            #expect(!MenuBarControlSession.driftEligibility(controller: controller, appState: appState, mechanism: mechanism).editOrMoveInFlight)
        }
        appState.itemManager.barSettling.note(.displayChanged(label: "test"))
        #expect(MenuBarControlSession.driftEligibility(controller: controller, appState: appState, mechanism: mechanism).isSettling)
    }

    @MainActor
    private final class Table {
        var values: [String: Double] = ["status:com.example.a::A": 100, "status:com.example.b::B": 200]
        var items: [MenuBarItem] = []
    }

    @Test("A pass counts as a write only when a scope key changed: not for a refused store, a table in order, or another key")
    func writesOnlyRealChanges() async {
        let manager = MenuBarItemManager()
        let table = Table()
        let pass = { (apply: @escaping @MainActor () -> Void) async -> (DriftCorrector.WriteResult, DriftCorrectionScope.Scope) in
            let scope = DriftCorrectionScope.Scope(identifiers: ["com.example.a:A"], keys: ["status:com.example.a::A"])
            let wrote = await MenuBarControlSession.writeDriftCorrection(manager: manager, prepare: { (["com.example.a:A"], scope) }, tableValues: { table.values }) { _, _ in
                #expect(DriftCorrectionScope.live == scope, "the apply runs under the scope")
                apply()
            }
            return (wrote, scope)
        }
        let (refused, refusedScope) = await pass { /* The store turned the write away. */ }
        #expect(refused == .unchanged)
        #expect(!refusedScope.isLive, "the scope ends with its pass")
        let (inOrder, _) = await pass { table.values["status:com.example.a::A"] = 100 }
        #expect(inOrder == .unchanged)
        let (otherKey, _) = await pass { table.values["status:com.example.b::B"] = 250 }
        #expect(otherKey == .unchanged)
        let (changed, _) = await pass { table.values["status:com.example.a::A"] = 300 }
        #expect(changed == .wrote)
    }

    @Test("A table unreadable after the write is unreadable, not written; a change made as the pass is called off still counts")
    func unreadableAndCancelled() async {
        let manager = MenuBarItemManager()
        let table = Table()
        var readable = true
        let scope = DriftCorrectionScope.Scope(identifiers: ["com.example.a:A"], keys: ["status:com.example.a::A"])
        let unreadable = await MenuBarControlSession.writeDriftCorrection(
            manager: manager, prepare: { (["com.example.a:A"], scope) }, tableValues: { readable ? table.values : nil }
        ) { _, _ in readable = false }
        #expect(unreadable == .unreadable, "an empty or unreadable table after the write is no proof of a write")
        var applied = false
        let unreadBefore = await MenuBarControlSession.writeDriftCorrection(
            manager: manager, prepare: { (["com.example.a:A"], scope) }, tableValues: { nil }
        ) { _, _ in applied = true }
        #expect(unreadBefore == .unchanged && !applied, "nothing to compare with: not applied, not counted")
        let task = Task { @MainActor in
            await MenuBarControlSession.writeDriftCorrection(
                manager: manager, prepare: { (["com.example.a:A"], scope) }, tableValues: { table.values }
            ) { _, _ in
                table.values["status:com.example.a::A"] = 500
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        #expect(await task.value == .wrote, "the table changed, so it counts, called off or not")
        #expect(await MenuBarControlSession.writeDriftCorrection(manager: nil, prepare: { nil }, tableValues: { nil }) { _, _ in } == .refused)
    }

    @Test("Through the session's write, a pass that changed no key uses up no attempt")
    func noAttemptForANoOp() async {
        let manager = MenuBarItemManager()
        let table = Table()
        let b = app("b", x: 130)
        table.items = [app("a", x: 100), b]
        let ids = table.items.map(\.uniqueIdentifier)
        let corrector = DriftCorrector(environment: .init(
            shouldRun: { true },
            eligibility: { DriftCorrection.Eligibility() },
            tableValues: { table.values },
            readDrawn: { table.items },
            recordedVisible: { ids },
            lastUserDragEnd: { nil },
            keys: { items, _ in Dictionary(items.map { ($0.canonicalIdentifier, "status:\($0.tag.namespace)::\($0.title ?? "")") }, uniquingKeysWith: { first, _ in first }) },
            write: { prepare in
                await MenuBarControlSession.writeDriftCorrection(manager: manager, prepare: prepare, tableValues: { table.values }) { _, _ in }
            },
            sleep: { _ in /* No debounce in the test. */ },
            schedule: { _ in AnyCancellable { /* The test drives the ticks. */ } }
        ))
        corrector.updateRunning()
        for _ in 0 ..< 5 {
            table.items = [app("a", x: 100), b]
            table.values["status:com.example.a::A"] = 400
            await corrector.check()
            table.items = [app("a", x: 160), b]
            table.values["status:com.example.a::A"] = 150
            await corrector.check()
        }
        #expect(corrector.walks == 10, "every look after a move was walked")
        var attempts = corrector.attempts
        let allowed = attempts.allows([app("a", x: 0).canonicalIdentifier], at: .now)
        #expect(allowed, "five passes that changed nothing used up no attempt")
    }

    @Test("Work started inside the scope doesn't write under it: automatic work spawned there, or anything once the pass ended")
    func scopeEndsWithItsPass() async {
        let key = "status:com.example.a::A"
        let scope = DriftCorrectionScope.Scope(identifiers: ["com.example.a:A"], keys: [key])
        let seen = Seen()
        let slot = AuthoredOrderApplySlot()
        let (spawned, applied, later) = DriftCorrectionScope.$current.withValue(scope) {
            seen.inside = OrderWriteOrigin.mayWrite(key, isExplicit: false, ownLocation: nil)
            let spawned = ExplicitLayoutEdit.automaticTask { seen.spawned = DriftCorrectionScope.current != nil }
            let applied = slot.start(explicit: false) { seen.applied = DriftCorrectionScope.current != nil }
            let later = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(20))
                seen.later = OrderWriteOrigin.mayWrite(key, isExplicit: false, ownLocation: nil)
            }
            return (spawned, applied, later)
        }
        scope.token.end()
        await spawned.value
        await applied.value
        await later.value
        #expect(seen.inside == true)
        #expect(seen.spawned == false, "ExplicitLayoutEdit.automaticTask, so LeftOutMemberWatch")
        #expect(seen.applied == false, "AuthoredOrderApplySlot")
        #expect(seen.later == false, "a plain Task inherits the value, but the pass has ended")
    }

    @Test("While a MenuBarAgent restart is handled, drift correction is gated; the slot clears when it's done")
    func restartGates() async throws {
        let (mechanism, directory) = mechanism(["module:Clock": 0], reader: Bar(apps: [:]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let scratch = try ResilienceDefaults()
        let appState = ProfileManager.$directoryOverride.withValue(directory.appending(path: "Profiles")) { AppState() }
        let controller = RebrabSectionController(context: PlainContext(), hider: PlainHider(), defaults: scratch.defaults, ownBundleIDs: [])
        let restarting = MenuBarControlSession.driftEligibility(controller: controller, appState: appState, mechanism: mechanism, restarting: true)
        #expect(restarting.agentRestarting && !restarting.allowsCorrection)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.noteMenuBarAgentRestarted()
        let task = try #require(session.restartTask)
        await task.value
        #expect(session.restartTask == nil)
    }

    @Test("Starting resilience twice keeps one set of work; stopping ends all of it")
    func resilienceIsIdempotent() throws {
        let (mechanism, directory) = mechanism(["module:Clock": 0], reader: Bar(apps: [:]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let scratch = try ResilienceDefaults()
        let appState = ProfileManager.$directoryOverride.withValue(directory.appending(path: "Profiles")) { AppState() }
        let controller = RebrabSectionController(context: PlainContext(), hider: PlainHider(), defaults: scratch.defaults, ownBundleIDs: [])
        let session = MenuBarControlSession(mechanism: mechanism)
        session.startResilience(controller: controller, appState: appState)
        let counts = (session.resilienceTasks.count, session.resilienceObservations.count)
        session.startResilience(controller: controller, appState: appState)
        #expect(session.resilienceTasks.count == counts.0)
        #expect(session.resilienceObservations.count == counts.1)
        #expect(OwnerHealthMonitor.shared.isRunning, "owner health starts with resilience")
        session.stopResilience()
        #expect(session.driftCorrector == nil && session.agentRestarts == nil && session.restartTask == nil)
        #expect(!OwnerHealthMonitor.shared.isRunning, "and stops with it, as Restore and Quit does")
        #expect(session.resilienceTasks.isEmpty && session.resilienceObservations.isEmpty)
    }

    @MainActor
    private final class Seen {
        var inside: Bool?
        var spawned: Bool?
        var applied: Bool?
        var later: Bool?
    }
}

// MARK: - The 30-day prune

/// On a scratch store: its MenuBarItemManager writes Defaults (the failure ledger).
@MainActor
@Suite("The retained snapshot prune", .scratchDefaults)
struct RetainedSnapshotPruneTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    @Test("Drawn entries are dated at most daily, undated ones start their clock, and dropped ones are forgotten")
    func lastSeenDates() throws {
        let stale = now.addingTimeInterval(-2 * day)
        let fresh = now.addingTimeInterval(-60)
        let next = try #require(RetainedSnapshotPrune.lastSeen(
            ["com.a:A": stale, "com.b:B": fresh, "com.gone:G": stale],
            retained: ["com.a:A", "com.b:B", "com.c:C"],
            drawn: ["com.a:A", "com.b:B"],
            now: now
        ))
        #expect(next == ["com.a:A": now, "com.b:B": fresh, "com.c:C": now])
        #expect(RetainedSnapshotPrune.lastSeen(next, retained: ["com.a:A", "com.b:B", "com.c:C"], drawn: ["com.b:B"], now: now) == nil)
    }

    @Test("A date in the future is taken as now")
    func futureDateClamped() throws {
        let future = now.addingTimeInterval(400 * day)
        let next = try #require(RetainedSnapshotPrune.lastSeen(["com.a:A": future], retained: ["com.a:A"], drawn: [], now: now))
        #expect(next["com.a:A"] == now)
        let later = now.addingTimeInterval(31 * day)
        #expect(RetainedSnapshotPrune.expired(
            retained: ["com.gone:A"], lastSeen: ["com.gone:A": future], drawn: [], savedLayoutIdentifiers: [], now: later, isInstalled: { _ in false }
        ).isEmpty, "a future date read at the prune counts from now, not from 30 days later")
    }

    @Test("Only an entry unseen for 30 days, of an app no longer installed and named by no profile or group, is dropped")
    func expiry() {
        let old = now.addingTimeInterval(-31 * day)
        let expired = RetainedSnapshotPrune.expired(
            retained: ["com.gone:A", "com.installed:B", "com.gone:Recent", "com.gone:Profile", "Google Chrome:Item-0", "com.gone:Drawn"],
            lastSeen: [
                "com.gone:A": old, "com.installed:B": old, "com.gone:Recent": now.addingTimeInterval(-29 * day),
                "com.gone:Profile": old, "Google Chrome:Item-0": old, "com.gone:Drawn": old,
            ],
            drawn: ["com.gone:Drawn"],
            savedLayoutIdentifiers: ["com.gone:Profile"],
            now: now,
            isInstalled: { $0 == "com.installed" }
        )
        #expect(expired == ["com.gone:A"])
    }

    private func controller(gone: MenuBarItem, shown: MenuBarItem, defaults: UserDefaults) -> (RebrabSectionController, PlainContext) {
        RetainedSnapshots.save([gone.canonicalIdentifier: gone, shown.canonicalIdentifier: shown], to: defaults)
        RetainedSnapshotPrune.save(
            [gone.canonicalIdentifier: now.addingTimeInterval(-40 * day), shown.canonicalIdentifier: now.addingTimeInterval(-40 * day)],
            to: defaults
        )
        let context = PlainContext()
        context.savedSectionOrder = ["hidden": [gone.uniqueIdentifier], "visible": [shown.uniqueIdentifier]]
        let controller = RebrabSectionController(context: context, hider: PlainHider(), defaults: defaults, ownBundleIDs: [])
        controller.pruneInputs.isAppInstalled = { $0 == "com.example.shown" }
        let now = now
        controller.pruneInputs.now = { now }
        return (controller, context)
    }

    @Test("The prune drops an expired snapshot once, against the bar drawn now, and keeps the item's section")
    func controllerPrunes() async throws {
        let scratch = try ResilienceDefaults()
        let gone = item("com.example.gone", "Gone", x: 10), shown = item("com.example.shown", "Shown", x: 40)
        let (controller, context) = controller(gone: gone, shown: shown, defaults: scratch.defaults)
        controller.pruneInputs.savedLayoutIdentifiers = { [] }
        context.liveItems = [shown]
        await controller.applyNow()
        #expect(controller.snapshot(for: gone.uniqueIdentifier) != nil, "the applications only date what is drawn")
        controller.pruneRetainedSnapshotsNow()
        #expect(controller.snapshot(for: gone.uniqueIdentifier) == nil, "the uninstalled app's snapshot is gone")
        #expect(controller.snapshot(for: shown.uniqueIdentifier) != nil)
        #expect(controller.section(for: gone.uniqueIdentifier) == .hidden, "its section stays, for a reinstall")
        #expect(RetainedSnapshots.load(from: scratch.defaults)[gone.canonicalIdentifier] == nil)
        #expect(RetainedSnapshotPrune.load(from: scratch.defaults)[shown.canonicalIdentifier] == now)
    }

    @Test("Profiles that can't be read keep every snapshot, and so does the default")
    func failsClosed() async throws {
        let scratch = try ResilienceDefaults()
        let gone = item("com.example.gone", "Gone", x: 10), shown = item("com.example.shown", "Shown", x: 40)
        let (controller, context) = controller(gone: gone, shown: shown, defaults: scratch.defaults)
        controller.pruneInputs.savedLayoutIdentifiers = { nil }
        context.liveItems = [shown]
        controller.pruneRetainedSnapshotsNow()
        #expect(controller.snapshot(for: gone.uniqueIdentifier) != nil)
        #expect(RetainedSnapshotPrune.Inputs().savedLayoutIdentifiers() == nil, "the default prunes nothing")
    }

    @Test("Unreadable groups or a failed manifest load keep an expired snapshot and its date", arguments: [false, true])
    func unreadableReferencesKeepSnapshots(manifestFailed: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        if manifestFailed {
            let orphan = directory.appending(path: "\(UUID().uuidString).json")
            try Data("{}".utf8).write(to: orphan)
        } else {
            Defaults.set(Data("broken".utf8), forKey: .menuBarItemGroups)
        }
        let manager = ProfileManager(profilesDirectory: directory)
        let groups = MenuBarItemGroupManager()
        let scratch = try ResilienceDefaults()
        let gone = item("com.example.gone", "Gone", x: 10), shown = item("com.example.shown", "Shown", x: 40)
        let (controller, context) = controller(gone: gone, shown: shown, defaults: scratch.defaults)
        context.liveItems = [shown]
        controller.pruneInputs.savedLayoutIdentifiers = {
            MenuBarControlSession.savedLayoutIdentifiers(in: manager, groups: groups.readableSnapshot)
        }

        controller.pruneRetainedSnapshotsNow()

        #expect(!controller.hasPrunedRetained)
        #expect(RetainedSnapshots.load(from: scratch.defaults)[gone.canonicalIdentifier] != nil)
        #expect(RetainedSnapshotPrune.load(from: scratch.defaults)[gone.canonicalIdentifier] == now.addingTimeInterval(-40 * day))
    }

    @Test("A profile list that is unreadable or empty means the profiles are unknown; a valid one doesn't")
    func unreadableManifest() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ResiliencePrune-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = directory.appending(path: "profiles.json")
        try Data("[{\"broken\": true}]".utf8).write(to: manifest)
        #expect(MenuBarControlSession.listedProfileIDs(manifest: manifest) == nil)
        try Data().write(to: manifest)
        #expect(MenuBarControlSession.listedProfileIDs(manifest: manifest) == nil, "a zero-byte file")
        try Data("[]".utf8).write(to: manifest)
        #expect(MenuBarControlSession.listedProfileIDs(manifest: manifest) == [])
        #expect(MenuBarControlSession.listedProfileIDs(manifest: directory.appending(path: "none.json")) == [], "no list yet")
        let dangling = directory.appending(path: "listed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dangling, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dangling.appending(path: "profiles.json").path, withDestinationPath: "/nonexistent/profiles.json")
        #expect(MenuBarControlSession.listedProfileIDs(manifest: dangling.appending(path: "profiles.json")) == nil, "listed but not readable isn't absent")
        let missingFolder = directory.appending(path: "gone", directoryHint: .isDirectory).appending(path: "profiles.json")
        #expect(MenuBarControlSession.listedProfileIDs(manifest: missingFolder) == nil, "a Profiles folder that can't be read isn't \"no profiles\"")
        let manager = ProfileManager(profilesDirectory: directory)
        #expect(manager.manifestURL.standardizedFileURL == manifest.standardizedFileURL, "the list ProfileManager itself reads")
        #expect(MenuBarControlSession.savedLayoutIdentifiers(in: manager, groups: .empty) == [], "a valid list matching the profiles held")
        try Data("not json".utf8).write(to: manifest)
        #expect(MenuBarControlSession.savedLayoutIdentifiers(in: manager, groups: .empty) == nil)
    }

    @Test("A profile list naming other profiles than ProfileManager holds prunes nothing")
    func manifestMustMatchTheProfilesHeld() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ResiliencePrune-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = ProfileManager(profilesDirectory: directory)
        #expect(manager.profiles.isEmpty)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let other = ProfileMetadata(id: UUID(), name: "Other", createdAt: now, modifiedAt: now)
        try encoder.encode([other]).write(to: manager.manifestURL)
        #expect(MenuBarControlSession.listedProfileIDs(manifest: manager.manifestURL) == [other.id])
        #expect(MenuBarControlSession.savedLayoutIdentifiers(in: manager, groups: .empty) == nil)
    }

    @Test("A saved layout's sections, map and item groups all count as referenced")
    func layoutNamesItsGroups() throws {
        var groups = MenuBarItemGroupSet.empty
        _ = groups.createGroup(name: nil, memberIdentifiers: ["com.example.g:G", "com.example.h:H"])
        let layout = MenuBarLayoutSnapshot(
            savedSectionOrder: ["visible": ["com.example.v:V"]], pinnedHiddenBundleIDs: [], pinnedAlwaysHiddenBundleIDs: [],
            customNames: [:], itemSectionMap: ["com.example.m:M": "hidden"], itemOrder: ["hidden": ["com.example.o:O"]], itemGroups: groups
        )
        let named = MenuBarControlSession.named(in: layout)
        for identifier in ["com.example.v:V", "com.example.m:M", "com.example.o:O", "com.example.g:G", "com.example.h:H"] {
            #expect(named.contains(SectionLayoutRecord.key(identifier)), "\(identifier)")
        }
    }

    @Test("Before the bar has been read, settled and steady, the prune waits")
    func waitsForASettledBar() {
        let manager = MenuBarItemManager()
        #expect(!MenuBarControlSession.barIsSettledForPrune(manager), "nothing read yet")
        manager.itemCache[.visible] = [item("com.example.a", "A")]
        #expect(MenuBarControlSession.barIsSettledForPrune(manager) == !ScreenLock.isLocked, "read, settled and steady")
        manager.barSettling.note(.displayChanged(label: "test"))
        #expect(!MenuBarControlSession.barIsSettledForPrune(manager), "settling")
    }
}
