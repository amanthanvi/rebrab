//
//  DriftCorrector.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import MenuBarModel

/// Watches a quiet bar for drift and writes the recorded Visible order back (DriftCorrection).
///
/// The item cache can't show drift: it lists Visible in the record's order, and an order-only change alters no
/// window or item set. So the corrector looks itself, every `DriftCorrection.interval` while the idle gate is open.
/// A look costs one preferences read: the bar is walked only when the rank order of every keyed item's key on the bar
/// (or the record) changed since the last walk, whatever that walk found, which is what any move of an item does. A bar
/// that disagrees with the record, or couldn't be read, is walked once and then left until something moves.
///
/// A change away from an agreeing bar is confirmed after the debounce and again once the pass holds the lane: the
/// gates, both orders and the drifted items are read anew, and a ⌘-drag that ended meanwhile calls it off. The pass
/// writes under DriftCorrectionScope, only the drifted items' keys. Only a pass that wrote counts towards the give-up.
@MainActor
final class DriftCorrector {
    /// What the corrector reads and does; the session supplies the app's, tests their own.
    struct Environment {
        /// Whether the corrector runs at all: the table is granted, Rebrab isn't stood down, the arrangement isn't Manual.
        var shouldRun: @MainActor () -> Bool
        var eligibility: @MainActor () -> DriftCorrection.Eligibility
        /// The order table's values: one preferences read.
        var tableValues: @MainActor () -> [String: Double]?
        /// The items one bar draws, without macOS's overflow; nil when the read can't be trusted.
        var readDrawn: @MainActor () async -> [MenuBarItem]?
        /// Everything the last readDrawn walked, overflowed and concealed items included: the peers keys resolve
        /// among, so a sibling off the bar still counts. Empty: the drawn items stand in.
        var walked: @MainActor () -> [MenuBarItem] = { [] }
        /// User input that arrived after the pass took the lane, or user work queued behind it (RepairOrchestrator).
        var userWorkIsWaiting: @MainActor () -> Bool = { false }
        /// The record's Visible order.
        var recordedVisible: @MainActor () -> [String]
        /// When the user's last ⌘-drag on the bar ended.
        var lastUserDragEnd: @MainActor () -> ContinuousClock.Instant?
        /// The table key of each of these items, by canonical identifier, resolved among all the drawn items.
        var keys: @MainActor (_ items: [MenuBarItem], _ peers: [MenuBarItem]) -> [String: String]
        /// Takes the lane, asks `prepare` for the order and scope (nil calls the pass off), writes, and says what
        /// came of it.
        var write: @MainActor (_ prepare: @escaping @MainActor () async -> (order: [String], scope: DriftCorrectionScope.Scope)?) async -> WriteResult
        /// Withdraws the pass's request when a correction is called off before it ran.
        var withdraw: @MainActor () -> Void = { /* Nothing was requested. */ }
        var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// Calls `tick` every interval while idle work may run.
        var schedule: @MainActor (_ tick: @escaping @MainActor () async -> Void) -> AnyCancellable = { tick in
            IdleGate.shared.repeating(every: 10, tolerance: 2) { await tick() }
        }
        /// Calls back each time idle work starts or stops being allowed (IdleGate): every display asleep, or the
        /// session inactive after a fast user switch.
        var observeIdleGate: @MainActor (_ onChange: @escaping @MainActor (Bool) -> Void) -> AnyCancellable = {
            IdleGate.shared.subscribe($0)
        }
    }

    /// What a pass came to.
    enum WriteResult: Equatable {
        /// A scope key's table value changed.
        case wrote
        /// The table read the same after the pass, or the pass prepared nothing.
        case unchanged
        /// The table couldn't be read back: the pass may have written, so it counts towards the give-up.
        case unreadable
        /// The lane or AutomaticWriteBudget turned the pass away.
        case refused
    }

    private let diagLog = DiagLog(category: "DriftCorrector")
    private let environment: Environment
    private(set) var baseline = DriftCorrection.Baseline()
    private(set) var attempts = DriftCorrection.Attempts()
    private var ticks: AnyCancellable?
    private var idleGate: AnyCancellable?
    private(set) var pending: Task<Void, Never>?
    /// The record and the rank order of the watched keys at the last walk: unchanged, nothing on the bar moved.
    private var lastLook: Signature?
    /// A look is under way: a tick that comes while one walks (a walk can take longer than the interval) skips.
    private var isLooking = false
    /// Bumped by callOff() and stop(): a look or pass suspended across one publishes and writes nothing.
    private(set) var generation = 0
    /// The table keys of every keyed item drawn at the last walk; the whole table before the first.
    private var watchedKeys: Set<String> = []
    private var lastDragEnd: ContinuousClock.Instant?
    /// How many bar walks the corrector made, for tests and the log.
    private(set) var walks = 0

    init(environment: Environment) {
        self.environment = environment
    }

    var isRunning: Bool {
        ticks != nil
    }

    /// Starts or stops the ticks as `shouldRun` says.
    func updateRunning() {
        if environment.shouldRun() {
            guard ticks == nil else { return }
            lastDragEnd = environment.lastUserDragEnd()
            ticks = environment.schedule { [weak self] in await self?.check() }
            // The ticks pause with the gate, but a correction already pending would still write: call it off.
            idleGate = environment.observeIdleGate { [weak self] allowed in
                if !allowed { self?.callOff() }
            }
        } else {
            stop()
        }
    }

    func stop() {
        ticks?.cancel()
        ticks = nil
        idleGate?.cancel()
        idleGate = nil
        callOff()
    }

    /// Calls off a pending correction and forgets the baseline: after an edit, a profile apply, a drag or a
    /// MenuBarAgent restart the bar must be seen agreeing again first.
    func callOff() {
        generation &+= 1
        if pending != nil {
            pending?.cancel()
            pending = nil
            environment.withdraw()
        }
        forget()
    }

    private func forget() {
        baseline.forget()
        lastLook = nil
    }

    private func look(recorded: [String], table: [String: Double]?) -> Signature? {
        guard let table else { return nil }
        let watched = watchedKeys.isEmpty ? table : table.filter { watchedKeys.contains($0.key) }
        return Signature(recorded: recorded, ranks: DriftCorrection.ranks(of: watched))
    }

    /// The bar as DriftCorrection reads it, with each drawn item's key, resolved among everything walked, and value.
    private func read(_ drawn: [MenuBarItem], recorded: [String], table: [String: Double]) -> (look: DriftCorrection.Look, keys: [String: String])? {
        let walked = environment.walked()
        let keys = environment.keys(drawn, walked.isEmpty ? drawn : walked)
        let values = keys.compactMapValues { table[$0] }
        return DriftCorrection.look(of: drawn, recorded: recorded, values: values).map { ($0, keys) }
    }

    /// The last ⌘-drag's end; one that moved since the last look forgets the baseline.
    private func noteDragEnd() -> ContinuousClock.Instant? {
        let dragEnd = environment.lastUserDragEnd()
        if dragEnd != lastDragEnd {
            lastDragEnd = dragEnd
            forget()
        }
        return dragEnd
    }

    /// One look at the bar. Starts a correction when it moved away from an agreeing order.
    func check() async {
        guard pending == nil, !isLooking, isRunning else { return }
        guard environment.shouldRun() else { return stop() }
        isLooking = true
        defer { isLooking = false }
        let dragEnd = noteDragEnd()
        let recorded = environment.recordedVisible()
        guard recorded.count > 1, environment.eligibility().allowsCorrection else { return forget() }
        // A table that can't be read is no look, and isn't walked for.
        guard let table = environment.tableValues() else { return forget() }
        if let current = look(recorded: recorded, table: table), current == lastLook { return }
        walks += 1
        let generation = generation
        let drawn = await environment.readDrawn()
        // Stopped or called off meanwhile (stand-down, a new session, Manual and back): this look publishes nothing.
        guard isRunning, generation == self.generation else { return }
        guard environment.eligibility().allowsCorrection, environment.lastUserDragEnd() == dragEnd else { return forget() }
        guard let reading = drawn.flatMap({ read($0, recorded: recorded, table: table) }) else {
            // Unreadable: no baseline, and no second walk until something on the bar moves.
            baseline.forget()
            lastLook = look(recorded: recorded, table: table)
            return diagLog.info("Drift: walk \(walks) couldn't read the bar")
        }
        let now = reading.look
        // Every keyed item, Apple's and unrecorded ones too: one moving refreshes the baseline.
        watchedKeys = Set(now.sequence.compactMap { reading.keys[$0] })
        lastLook = look(recorded: recorded, table: table)
        let drifted = baseline.observe(now, recorded: recorded)
        diagLog.info("Drift: walk \(walks), \(now.members.count) recorded item(s) drawn, \(baseline.hasAgreed ? "a baseline" : "no baseline")")
        if let drifted { await correct(drifted, dragEnd: dragEnd) }
    }

    /// Runs one correction as the pending pass, which callOff() cancels.
    private func correct(_ drifted: Set<String>, dragEnd: ContinuousClock.Instant?) async {
        diagLog.info("Drift: \(drifted.count) Visible item(s) left the recorded order; confirming in \(DriftCorrection.debounce)")
        let task: Task<Void, Never> = Task { @MainActor [weak self] in
            guard let self else { return }
            await confirmAndWrite(drifted, dragEnd: dragEnd)
        }
        pending = task
        await task.value
        if pending == task { pending = nil }
    }

    /// After the debounce, and again inside the lane, reads everything anew; writes only if the same items are still
    /// out of place. A correction that wrote counts towards the give-up.
    private func confirmAndWrite(_ drifted: Set<String>, dragEnd: ContinuousClock.Instant?) async {
        let generation = generation
        do { try await environment.sleep(DriftCorrection.debounce) } catch { return }
        let written = WrittenItems()
        let result = await environment.write { [weak self] in
            guard let self else { return nil }
            let prepared = await prepare(drifted, dragEnd: dragEnd, generation: generation)
            switch prepared {
            case let .write(order, scope):
                written.identifiers = scope.identifiers
                return (order, scope)
            case let .skip(reason):
                written.reason = reason
                return nil
            }
        }
        switch result {
        case .wrote, .unreadable:
            // Counted even when called off meanwhile: the table changed, or may have.
            attempts.record(written.identifiers, at: .now)
            diagLog.info(result == .wrote
                ? "Drift: wrote the recorded order back for \(written.identifiers.count) item(s)"
                : "Drift: the table couldn't be read back after writing \(written.identifiers.count) item(s); counted as written")
            forget()
        case .refused:
            abandon(written.reason ?? "the repair lane or the automatic write budget turned the pass away")
        case .unchanged:
            abandon(written.reason ?? (written.identifiers.isEmpty ? "the bar no longer shows the drift" : "the pass changed no key"))
        }
    }

    private enum Preparation {
        case write(order: [String], scope: DriftCorrectionScope.Scope)
        case skip(String)
    }

    /// Whether the pass started under `generation` may still write: running, not called off, every gate open, no
    /// user work waiting. Asked in prepare and again by the write, right before the store call (Scope.mayWriteNow).
    private func mayWrite(generation: Int) -> Bool {
        isRunning && generation == self.generation && environment.shouldRun() && environment.eligibility().allowsCorrection
            && !environment.userWorkIsWaiting()
    }

    /// The order and scope to write now, or why not: the drift is gone, a gate closed, the give-up holds, or the
    /// correction would have to move an item it doesn't write or one with no sign of having moved. Which items moved,
    /// and where they go back, are read against the agreeing look (DriftCorrection.moved, correctedOrder); the scope
    /// carries that plan, which the write checks again (DriftCorrectionScope.refusal).
    private func prepare(_ drifted: Set<String>, dragEnd: ContinuousClock.Instant?, generation: Int) async -> Preparation {
        guard !Task.isCancelled, mayWrite(generation: generation), environment.lastUserDragEnd() == dragEnd
        else { return .skip("a gate closed or a ⌘-drag ended") }
        guard let base = baseline.look else { return .skip("the bar must be seen agreeing again first") }
        let recorded = environment.recordedVisible()
        guard let table = environment.tableValues() else { return .skip("the order table couldn't be read") }
        guard let drawn = await environment.readDrawn(), !Task.isCancelled, mayWrite(generation: generation),
              environment.lastUserDragEnd() == dragEnd,
              let reading = read(drawn, recorded: recorded, table: table)
        else { return .skip("a gate closed, a ⌘-drag ended, or the bar couldn't be read") }
        let now = reading.look, keys = reading.keys
        let known = Set(base.members)
        guard DriftCorrection.misplaced(recorded: recorded, drawn: now.members.filter(known.contains)) != nil,
              let moved = DriftCorrection.moved(from: base, to: now), moved.isSubset(of: drifted)
        else { return .skip("the bar no longer shows the drift") }
        guard moved.isSubset(of: Set(now.members)) else {
            return .skip("an item drift correction doesn't write moved (Apple's, or one the record doesn't name)")
        }
        guard DriftCorrection.everyValueChanged(moved, from: base, to: now) else {
            return .skip("an item taken for moved has the table value it had when the bar agreed")
        }
        guard attempts.allows(moved, at: .now) else {
            diagLog.warning("Drift: \(moved.count) item(s) keep returning out of order; letting the bar's order stand")
            return .skip("given up on items that keep returning out of order")
        }
        guard let correction = DriftCorrection.correctedOrder(of: drawn, base: base, moved: moved) else {
            return .skip("no neighbour from the agreeing look is left to put a drifted item back beside")
        }
        guard let plan = Self.plan(moved, keys: keys, anchors: correction.anchors, agreed: base.values, drawn: drawn) else {
            return .skip("no table key, or no key of its own, names a drifted item")
        }
        diagLog.info("Drift: writing the recorded order back for \(moved.count) item(s)")
        var scope = DriftCorrectionScope.Scope(identifiers: moved, keys: Set(plan.values.map(\.key)))
        scope.plan = plan
        scope.agreeing = Set(base.sequence)
        scope.mayWriteNow = { [weak self] in self?.mayWrite(generation: generation) ?? false }
        return .write(order: correction.order, scope: scope)
    }

    /// Each moved item's key, owner, anchor and value at the agreeing look, as the write must find them; nil when one
    /// has no key, anchor or agreeing value, or two share a key.
    private static func plan(
        _ moved: Set<String>,
        keys: [String: String],
        anchors: [String: DriftCorrection.Anchor],
        agreed: [String: Double],
        drawn: [MenuBarItem]
    ) -> [String: DriftCorrectionScope.PlannedMove]? {
        var plan: [String: DriftCorrectionScope.PlannedMove] = [:]
        for identifier in moved {
            guard let key = keys[identifier], let anchor = anchors[identifier], let agreedValue = agreed[identifier],
                  let item = drawn.first(where: { $0.canonicalIdentifier == identifier })
            else { return nil }
            plan[identifier] = DriftCorrectionScope.PlannedMove(key: key, owner: item.sourcePID ?? item.ownerPID, anchor: anchor, agreedValue: agreedValue)
        }
        guard Set(plan.values.map(\.key)).count == plan.count else { return nil }
        return plan
    }

    /// Why the last pass wrote nothing, for tests and the log.
    private(set) var lastAbandonReason: String?

    private func abandon(_ reason: String) {
        lastAbandonReason = reason
        diagLog.info("Drift: not corrected, \(reason)")
        environment.withdraw()
        forget()
    }
}

/// The items a pass prepared to write, or why it wrote nothing, read back once it has run.
@MainActor
private final class WrittenItems {
    var identifiers: Set<String> = []
    var reason: String?
}

/// What a walk saw of the table: the record and the rank order of the watched keys.
private struct Signature: Equatable {
    var recorded: [String]
    var ranks: [String]
}
