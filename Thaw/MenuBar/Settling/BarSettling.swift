//
//  BarSettling.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Whether the menu bar is still settling after Thaw's launch, an app launch, a display change or a spacing
/// wave, or was disturbed recently enough to hold a purpose off. The item cache's owner attaches the Host.
@MainActor
final class BarSettling {
    private static let diagLog = DiagLog(category: "BarSettling")
    static nonisolated let stableTarget = 3

    /// Monotonic, so a wall-clock change can neither open nor close a hold.
    let now: @MainActor () -> ContinuousClock.Instant
    private let sleep: @MainActor (Duration) async throws -> Void
    private let pollInterval: Duration
    private let minimumDuration: Duration
    private var host = Host.idle

    private(set) var isSettling = false
    /// The ids of settles' end work (host.didSettle) still running. isSettling reads false while it runs (#473).
    private(set) var endWorkInFlight: Set<Int> = []
    private var lastEndWorkID = 0
    private var endWorkWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var kind: Kind?
    /// Bundle IDs the running settle waits on, including those of launches that yielded to it.
    private(set) var expectedBundleIDs = Set<String>()
    private var deadline: ContinuousClock.Instant?
    /// Whether the running settle waits for a quiet bar. It outlives a replacement, like the later deadline.
    private var waitsForQuietBar = false
    /// When the running settle's quiet period started, besides the last bar disturbance: the end of a wave that awaits
    /// no app. It outlives a replacement, as the quiet-bar wait does.
    private var quietAfter: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    /// The last wake, display invalidation or shift seen while reading the bar.
    private(set) var lastBarDisturbance: ContinuousClock.Instant?
    private(set) var lastRevealChange: ContinuousClock.Instant?
    /// Set by the section controller for the length of a reveal or hide layout.
    private(set) var isRevealTransitionActive = false
    private(set) var lastRestrictionChange: ContinuousClock.Instant?
    private(set) var lastNativeBarChange: ContinuousClock.Instant?
    private var thawPressFlipsDisplayUntil: ContinuousClock.Instant?

    init(
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0, tolerance: .milliseconds(100)) },
        pollInterval: Duration = Constants.MenuBarTuning.startupSettlingPollInterval,
        minimumDuration: Duration = Constants.MenuBarTuning.startupMenuBarHostSettleDelay
    ) {
        self.now = now
        self.sleep = sleep
        self.pollInterval = pollInterval
        self.minimumDuration = minimumDuration
    }

    /// Set once by the owner of the item cache.
    func attach(_ host: Host) {
        self.host = host
    }

    /// A weaker disturbance joins a stronger settle and adds its bundle IDs; otherwise it replaces the
    /// settle, keeping the later deadline. Disturbances that start no settle only move their clock.
    func note(_ disturbance: Disturbance) {
        switch disturbance {
        case .spacingWaveEnded:
            callOff(disturbance)
        case .screensWoke, .displaysInvalidated, .barLayoutShifted:
            lastBarDisturbance = now()
        case .revealedSectionChanged:
            lastRevealChange = now()
        case let .revealTransition(active):
            isRevealTransitionActive = active
        case .restrictionChanged:
            lastRestrictionChange = now()
        case .nativeBarChanged:
            lastNativeBarChange = now()
        case .thawPressFlipsDisplay:
            thawPressFlipsDisplayUntil = now().advanced(by: Self.thawPressFlipWindow)
        case .thawLaunched, .appLaunched, .displayChanged, .spacingWaveStarted, .appsRelaunched:
            if let incoming = disturbance.kind {
                startSettle(disturbance, kind: incoming)
            }
        }
    }

    /// Whether the active display change about to be seen came from Thaw's own press. A yes is used up,
    /// so only the first display change after the press is Thaw's.
    func takeThawPressDisplayFlip() -> Bool {
        guard let until = thawPressFlipsDisplayUntil, now() < until else { return false }
        thawPressFlipsDisplayUntil = nil
        return true
    }

    /// Follows any settle that replaces the awaited one, through the work its host owes afterwards.
    /// Returns early if the caller is cancelled.
    func settled() async {
        await SettlingWait.follow(isSettling: { isSettling }, currentTask: { task })
    }

    private func startSettle(_ disturbance: Disturbance, kind incoming: Kind) {
        let label = disturbance.label
        let merged = expectedBundleIDs.union(disturbance.expectedBundleIDs)
        if let existing = kind, Self.yields(incoming: incoming, to: existing) {
            expectedBundleIDs = merged
            Self.diagLog.debug("\(label): settling start ignored; \(existing) settling already in flight")
            return
        }

        let maxDuration = disturbance.maxDuration
        let newDeadline = now().advanced(by: maxDuration)
        let deadline = max(self.deadline ?? newDeadline, newDeadline)
        self.deadline = deadline
        expectedBundleIDs = merged
        // A launch that replaces a display change's settle keeps its quiet-bar wait: macOS is still re-laying the bar,
        // and a launch's expected-set verdict would otherwise end the settle as soon as the app is back.
        let waitsForQuietBar = disturbance.waitsForQuietBar || (isSettling && self.waitsForQuietBar)
        self.waitsForQuietBar = waitsForQuietBar
        let quietAfter = disturbance.startsQuietClock ? now() : (isSettling ? self.quietAfter : nil)
        self.quietAfter = quietAfter
        let adopts = Self.adoptsObservedMembership(incoming: incoming, replacing: kind)
        kind = incoming
        // Only a settle still polling is cancelled, and it exits without touching shared state. Work owed by
        // one that already settled runs to its end: it re-applies the profile, whose wave lands here.
        if isSettling {
            task?.cancel()
        }
        isSettling = true
        host.didStart()
        Self.diagLog.debug("\(label): settling period started (max duration: \(maxDuration))")
        task = ExplicitLayoutEdit.automaticTask { [weak self] in
            guard let self else { return }
            await run(
                disturbance,
                until: deadline,
                adopts: adopts,
                waitsForSet: !merged.isEmpty,
                quiet: waitsForQuietBar ? .after(quietAfter) : .notAwaited
            )
        }
    }

    // MARK: Rules

    static nonisolated func yields(incoming: Kind, to existing: Kind) -> Bool {
        switch incoming {
        case .preflight: existing != .preflight
        case .event: existing == .cold || existing == .expectedSet
        case .cold, .expectedSet: false
        }
    }

    /// A concealed item's weight can still sit in the Visible band in Manual, so a read after a later
    /// settle would undo Layout edits. An app relaunch that takes over the launch settle still owes it.
    static nonisolated func adoptsObservedMembership(incoming: Kind, replacing existing: Kind?) -> Bool {
        incoming == .cold || existing == .cold
    }

    /// A count-stable settle also needs barQuiet: after a display change macOS keeps re-laying the bar
    /// past a stable count, and a restore read from those frames scrambles it. Only new, complete reads count.
    static nonisolated func verdict(
        for sample: Sample,
        expecting: Set<String>?,
        minimumElapsed: Bool,
        barQuiet: Bool,
        streak: inout Streak
    ) -> Verdict {
        let pidsOK = sample.managedCount > 0 && sample.unresolvedPIDs <= 1
        if let expecting {
            let missing = expecting.subtracting(sample.bundleIDs)
            if missing.isEmpty, pidsOK, minimumElapsed, sample.hostReady {
                return .settled
            }
            return .waiting(.missing(missing))
        }

        // A poll that coalesced into a running read sees that read again, so only a new read counts.
        if let read = sample.readGeneration {
            guard read != streak.lastReadGeneration else { return .waiting(.sameRead) }
            streak.lastReadGeneration = read
        }
        guard sample.readComplete else {
            streak.stablePolls = 0
            streak.lastSeenCount = -1
            return .waiting(.readIncomplete)
        }
        if pidsOK, sample.managedCount == streak.lastSeenCount, minimumElapsed, sample.hostReady, barQuiet {
            streak.stablePolls += 1
            return streak.stablePolls >= stableTarget ? .settled : .waiting(.counting)
        }
        let wait: Wait = if sample.managedCount != streak.lastSeenCount {
            .countChanged(from: streak.lastSeenCount, to: sample.managedCount)
        } else if !minimumElapsed {
            .minimumNotElapsed
        } else if !sample.hostReady {
            .hostNotReady
        } else if !barQuiet {
            .barNotQuiet
        } else {
            .pidsUnresolved
        }
        streak.stablePolls = 0
        streak.lastSeenCount = sample.managedCount
        return .waiting(wait)
    }

    // MARK: Running a settle

    private func run(
        _ disturbance: Disturbance,
        until deadline: ContinuousClock.Instant,
        adopts: Bool,
        waitsForSet: Bool,
        quiet: QuietWait
    ) async {
        let label = disturbance.label
        await host.awaitInitialRead()

        var streak = Streak()
        var hitDeadline = false
        let startedAt = now()
        if waitsForSet {
            Self.diagLog.debug("\(label): waiting for \(expectedBundleIDs.count) expected bundle ID(s) to reattach")
        }

        while !Task.isCancelled {
            if now() > deadline {
                Self.diagLog.debug("\(label): settling hit max deadline (\(deadline)), ending with fallback")
                hitDeadline = true
                break
            }
            let sample = await host.sample()
            let barQuiet = if case let .after(instant) = quiet { isBarQuiet(alsoAfter: instant) } else { true }
            // Read on every poll: an app launch that yielded to this wait adds its ID later.
            var verdict = Self.verdict(
                for: sample,
                expecting: waitsForSet ? expectedBundleIDs : nil,
                minimumElapsed: startedAt.duration(to: now()) >= minimumDuration,
                barQuiet: barQuiet,
                streak: &streak
            )
            // The expected-set verdict ignores the quiet clock, so a display change's carried-over wait is held here.
            if verdict == .settled, !barQuiet {
                verdict = .waiting(.barNotQuiet)
            }
            if verdict == .settled {
                logSettled(label, sample: sample, waitsForSet: waitsForSet)
                break
            }
            if case let .waiting(wait) = verdict {
                logWaiting(label, wait)
            }
            do {
                try await sleep(pollInterval)
            } catch is CancellationError {
                Self.diagLog.debug("\(label): settling task cancelled")
                return
            } catch {
                return
            }
        }

        guard !Task.isCancelled else { return }
        clear()
        // In the same turn as clear(), so no reader sees neither the settle nor its end work.
        let endWork = beginEndWork()
        defer { endEndWork(endWork) }
        Self.diagLog.debug("\(label): settling period ended")
        await host.didSettle(Ending(disturbance: disturbance, adoptsObservedMembership: adopts, hitDeadline: hitDeadline))
    }

    /// Refused while relaunched apps are still awaited, during the launch settle, and during a display, launch or
    /// wave-end settle the preflight joined: a partial cache would report every item in place.
    private func callOff(_ disturbance: Disturbance) {
        let label = disturbance.label
        guard isSettling else { return }
        if !expectedBundleIDs.isEmpty {
            Self.diagLog.debug("\(label): settling cancel ignored; \(expectedBundleIDs.count) expected bundle ID(s) still pending")
            return
        }
        switch kind {
        case .cold:
            Self.diagLog.debug("\(label): settling cancel ignored; performSetup settling in flight")
            return
        case .event:
            Self.diagLog.debug("\(label): settling cancel ignored; display, launch or wave-end settling in flight")
            return
        case .preflight, .expectedSet, nil:
            break
        }
        task?.cancel()
        task = nil
        clear()
        Self.diagLog.debug("\(label): settling period cancelled")
    }

    /// Nothing is settling any more. A settle called off waits on no app (callOff refuses one that does).
    private func clear() {
        isSettling = false
        deadline = nil
        waitsForQuietBar = false
        quietAfter = nil
        expectedBundleIDs.removeAll()
        kind = nil
    }
}

// MARK: End work (#473)

extension BarSettling {
    /// Whether a settle or its end work is running. Restore and Rebuild refuse in the lane on it: the end work can apply the
    /// active profile again, which enters the lane, so neither is waited for while the lane is held (LayoutBackups).
    var isSettlingOrEnding: Bool {
        isSettling || !endWorkInFlight.isEmpty
    }

    /// Marks a settle's end work as running and returns its id. run brackets host.didSettle with it; a test holds end work so.
    func beginEndWork() -> Int {
        lastEndWorkID += 1
        endWorkInFlight.insert(lastEndWorkID)
        return lastEndWorkID
    }

    func endEndWork(_ id: Int) {
        endWorkInFlight.remove(id)
        let waiters = endWorkWaiters
        endWorkWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// settled(), then the end work running when settled() returned. End work that starts later isn't waited for: Restore
    /// and Rebuild refuse it. Only LayoutBackups.settleBeforeBackup calls this (the lint rule
    /// settled_through_end_work_before_backup), never anything end work runs: end work awaits the profile apply it starts,
    /// and that apply waits with settled(), which returns at once while end work runs. A caller reached from end work
    /// would wait for itself. Unlike settled(), it doesn't return early when cancelled: nothing cancels a Restore or a
    /// Rebuild, and the next endEndWork resumes it.
    func settledThroughEndWork() async {
        await settled()
        let awaited = endWorkInFlight
        while !awaited.isDisjoint(with: endWorkInFlight) {
            await withCheckedContinuation { endWorkWaiters.append($0) }
        }
    }

    #if DEBUG
        /// Tests: how many settledThroughEndWork() calls wait for end work now.
        var endWorkWaiterCountForTesting: Int {
            endWorkWaiters.count
        }
    #endif
}

// MARK: Log

extension BarSettling {
    private func logSettled(_ label: String, sample: Sample, waitsForSet: Bool) {
        if waitsForSet {
            Self.diagLog.debug("\(label): all expected bundle ID(s) reattached, ending early")
        } else {
            Self.diagLog.debug(
                "\(label): settled (count=\(sample.managedCount) stable for \(Self.stableTarget) polls, \(sample.unresolvedPIDs) nil PIDs), ending early"
            )
        }
    }

    private func logWaiting(_ label: String, _ wait: Wait) {
        switch wait {
        case let .missing(missing):
            Self.diagLog.debug("\(label): \(missing.count) bundle ID(s) still missing: \(missing.sorted().joined(separator: ", "))")
        case let .countChanged(from, to):
            Self.diagLog.debug("\(label): count changed \(from) -> \(to), resetting stability")
        case .minimumNotElapsed:
            Self.diagLog.debug("\(label): count stable but minimum settle \(minimumDuration) not elapsed yet")
        case .hostNotReady:
            Self.diagLog.debug("\(label): waiting for menu bar host modules (MenuBarAgent / BentoBox)")
        case .barNotQuiet:
            Self.diagLog.debug("\(label): waiting for the bar to go quiet after the display change or the wave")
        case .sameRead, .readIncomplete:
            Self.diagLog.debug("\(label): \(wait == .sameRead ? "poll skipped: same read" : "read incomplete, resetting stability")")
        case .counting, .pidsUnresolved:
            break
        }
    }
}
