//
//  BarSettling+Values.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

extension BarSettling {
    /// How authoritative a settle is, so a weaker one cannot tear down a stronger one in flight.
    nonisolated enum Kind: Equatable, Sendable {
        /// Thaw's own launch. Only another launch or a relaunch wait can replace it.
        case cold
        /// Holds restores off while a spacing wave runs. The wave's end can call it off.
        case preflight
        /// Waits out a display change, an app launch or the end of a spacing wave that awaits no app. A spacing
        /// preflight joins it rather than replacing it, so a wave that does nothing cannot skip its post-settle restore,
        /// and a wave's end can't call it off.
        case event
        /// Waits for specific relaunched bundle IDs to reattach.
        case expectedSet
    }

    /// Something that moved or may move the bar. The labels are only for the log.
    nonisolated enum Disturbance: Equatable, Sendable {
        case thawLaunched
        /// An app with a tracked item launched; the settle waits for its item to reattach.
        case appLaunched(bundleID: String)
        /// The display arrangement changed. Its settle also waits for the bar to stop re-laying.
        case displayChanged(label: String)
        /// A spacing wave is about to run and may relaunch apps.
        case spacingWaveStarted(cause: String?)
        /// The wave relaunched apps; the settle waits for the named ones to reattach. With none named (every
        /// relaunched app concealed, #231), it waits for a steady, quiet bar instead.
        case appsRelaunched(expecting: Set<String>, cause: String?)
        /// The wave relaunched nothing, failed or was cancelled, so its preflight may be called off.
        case spacingWaveEnded(cause: String?, outcome: WaveOutcome)
        /// The screens woke, and MenuBarAgent re-lays the bar after that.
        case screensWoke
        /// The display environment dropped its snapshot.
        case displaysInvalidated
        /// A read of the bar found items arriving or leaving, a frame mid-layout or a section revealed.
        case barLayoutShifted
        /// The revealed section changed, so the bar reflows for a moment.
        case revealedSectionChanged
        /// The section controller started or finished laying out a reveal or hide.
        case revealTransition(active: Bool)
        /// The section controller tore down and rebuilt its restriction, so macOS reflows the whole bar.
        case restrictionChanged
        /// macOS hid or showed the menu bar for an app's presentation.
        case nativeBarChanged
        /// Thaw is about to open an item on another display, which makes that display active.
        case thawPressFlipsDisplay
    }

    /// What a caller is about to do that a disturbed bar should hold off.
    nonisolated enum Purpose: Equatable, Sendable {
        /// Nudging MenuBarAgent to re-read item widths, which flickers while the bar is already reflowing.
        case agentNudge
        /// Copying the live order into the saved order.
        case savedOrderMirror
        /// Moving items or writing positions while macOS may be hiding or showing the bar.
        case barMutation
        /// An automatic reorder or saved-layout re-apply, which would take a restriction reflow for drift.
        case layoutReorder
        /// The structural normalization pass, which re-lays the control items.
        case structuralPass
    }

    /// Why a purpose is held off.
    nonisolated enum Hold: Equatable, Sendable {
        case settling
        case revealReflow
        case revealTransition
        case barNotQuiet
        case nativeBarChanging
        case restrictionReflow
    }

    /// Whether a running settle waits for a quiet bar, and from when, besides the last bar disturbance seen.
    nonisolated enum QuietWait: Equatable, Sendable {
        case notAwaited
        case after(ContinuousClock.Instant?)
    }

    nonisolated enum WaveOutcome: String, Sendable {
        case noOp
        case cancelled
        case error
    }

    /// One look at the cached items, taken after a fresh cache pass.
    nonisolated struct Sample: Equatable, Sendable {
        var managedCount = 0
        var unresolvedPIDs = 0
        /// Whether MenuBarAgent or BentoBox items are cached yet.
        var hostReady = false
        var bundleIDs: Set<String> = []
        /// Which read of the bar the sample came from, or nil when the host does not number its reads.
        var readGeneration: UInt64?
        /// False when the read ran out of time or was filled in from older items.
        var readComplete = true
    }

    /// How a settle ended, for the work owed afterwards.
    nonisolated struct Ending: Equatable, Sendable {
        let disturbance: Disturbance
        /// Whether to read sections from the bar's stored weights: only after Thaw's own launch.
        let adoptsObservedMembership: Bool
        let hitDeadline: Bool
    }

    /// What the owner of the item cache does for a settle.
    struct Host {
        var awaitInitialRead: @MainActor () async -> Void
        var sample: @MainActor () async -> Sample
        /// Runs when a settle starts or replaces another, not when one yields.
        var didStart: @MainActor () -> Void
        /// Runs inside the settle's task, so settled() also waits for it.
        var didSettle: @MainActor (Ending) async -> Void

        /// Never settles before the deadline: with no items cached the count never holds.
        static let idle = Host(
            awaitInitialRead: { /* Nothing to wait for. */ },
            sample: { Sample() },
            didStart: { /* Nothing to call off. */ },
            didSettle: { _ in /* Nothing owed. */ }
        )
    }

    /// Where a count-stability settle stands between polls.
    nonisolated struct Streak: Equatable, Sendable {
        var lastSeenCount = -1
        var stablePolls = 0
        /// The read the last counted poll came from, so a coalesced poll of the same read is skipped.
        var lastReadGeneration: UInt64?
    }

    nonisolated enum Verdict: Equatable, Sendable {
        case settled
        case waiting(Wait)
    }

    /// Why a poll did not settle, for the log.
    nonisolated enum Wait: Equatable, Sendable {
        case missing(Set<String>)
        case counting
        case countChanged(from: Int, to: Int)
        case minimumNotElapsed
        case hostNotReady
        case barNotQuiet
        /// The count held but source PIDs are still unresolved.
        case pidsUnresolved
        /// The poll saw the same read as the previous one, so it does not count.
        case sameRead
        /// The read missed part of the bar, so the streak starts over.
        case readIncomplete
    }
}

nonisolated extension BarSettling.Disturbance {
    /// The log label, matching the reason strings the settle used to be started with.
    var label: String {
        switch self {
        case .thawLaunched: "performSetup"
        case .appLaunched: "appLaunch"
        case let .displayChanged(label): label
        case let .spacingWaveStarted(cause): Self.spacingLabel(cause) + ":preflight"
        case let .appsRelaunched(_, cause): Self.spacingLabel(cause)
        case let .spacingWaveEnded(cause, outcome): Self.spacingLabel(cause) + ":\(outcome.rawValue)"
        case .screensWoke: "screensWoke"
        case .displaysInvalidated: "displaysInvalidated"
        case .barLayoutShifted: "barLayoutShifted"
        case .revealedSectionChanged: "revealedSectionChanged"
        case let .revealTransition(active): active ? "revealTransitionBegan" : "revealTransitionEnded"
        case .restrictionChanged: "restrictionChanged"
        case .nativeBarChanged: "nativeBarChanged"
        case .thawPressFlipsDisplay: "thawPressFlipsDisplay"
        }
    }

    /// The settle this disturbance starts, or nil when it only moves a clock or ends a wave.
    var kind: BarSettling.Kind? {
        switch self {
        case .thawLaunched: .cold
        case .appLaunched, .displayChanged: .event
        case .spacingWaveStarted: .preflight
        // Its own IDs, not the shared set: a launch that yielded leaves its ID there, and counting it would replace
        // the launch settle. With none, an event: the next wave's preflight (the profile reapply that follows a
        // Displays wave) joins it, and that wave's no-op end can't call it off before its post-settle work (#255).
        case let .appsRelaunched(expecting, _): expecting.isEmpty ? .event : .expectedSet
        case .spacingWaveEnded, .screensWoke, .displaysInvalidated, .barLayoutShifted, .revealedSectionChanged, .revealTransition,
             .restrictionChanged, .nativeBarChanged, .thawPressFlipsDisplay: nil
        }
    }

    var expectedBundleIDs: Set<String> {
        switch self {
        case let .appLaunched(bundleID): [bundleID]
        case let .appsRelaunched(expecting, _): expecting
        default: []
        }
    }

    /// Generous, because some apps take tens of seconds to reattach. An app launch settles on one item; its clock
    /// starts when the process enters the running list, about 1.5 s before NSWorkspace's launch notice would.
    var maxDuration: Duration {
        if case .appLaunched = self {
            .seconds(12)
        } else {
            .seconds(60)
        }
    }

    /// A display change, and the end of a wave that awaits no app: with nothing to wait for, a steady count alone
    /// could end it while the relaunched apps' items are still being laid out.
    var waitsForQuietBar: Bool {
        if case .displayChanged = self {
            true
        } else {
            startsQuietClock
        }
    }

    /// The end of a wave that awaits no app: its quiet period counts from now, not only from the last bar
    /// disturbance seen, since the wave's relaunches move the bar without a read seeing them.
    var startsQuietClock: Bool {
        if case let .appsRelaunched(expecting, _) = self {
            expecting.isEmpty
        } else {
            false
        }
    }

    /// The relaunched apps a spacing wave's settle waits for. One that Standard's assertion left out both when the wave
    /// started and when it ended can't re-pair: its item registers with no extras menu bar until the app is allowed
    /// (#231), so waiting on it would hold move passes for the wave's full 60 s. One allowed at either end may have
    /// relaunched allowed, so it's still awaited.
    ///
    /// This waits only for the allowed ones while the assertion stays up. A concealed app whose launch was noted while
    /// it was down (the item manager's own launch settle, #246) stays in the settle's shared set, and is still awaited.
    /// With every relaunched app left out, the expectation is empty, and `.appsRelaunched` then waits for a steady,
    /// quiet bar (`.event`), which a following wave's preflight joins and can't call off, and ends with the host's
    /// post-settle work.
    static func expectedAfterWave(recovered: Set<String>, concealedAtStart: Set<String>, concealedAtEnd: Set<String>) -> Set<String> {
        recovered.subtracting(concealedAtStart.intersection(concealedAtEnd))
    }

    private static func spacingLabel(_ cause: String?) -> String {
        cause.map { "spacingRelaunch:\($0)" } ?? "spacingRelaunch"
    }
}
