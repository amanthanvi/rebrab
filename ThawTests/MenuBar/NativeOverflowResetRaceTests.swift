//
//  NativeOverflowResetRaceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SB-011: an invalidation the engine finds itself (a new MenuBarAgent, a changed set of displays) is the same one the
/// presence makes: the engine's floor moves before it chooses evidence, the presence hears at once through the app's context,
/// and a refresh that an invalidation overtook publishes none of its batch, for any display.
@MainActor
@Suite("A reset the engine finds inside a refresh", .serialized, .scratchDefaults, .timeLimit(.minutes(5)))
struct NativeOverflowResetRaceTests {
    private let main = CGMainDisplayID()
    private let other: CGDirectDisplayID = 0x7B02
    private let stale = ContinuousClock.now - .seconds(60)
    private let fresh = ContinuousClock.now + .seconds(60)

    private func bar(pid: Int32) -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: pid, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [])
    }

    private func engine(context: (any SectionControlContext)?) throws -> RebrabSectionController {
        let defaults = try #require(UserDefaults(suiteName: "NativeOverflowResetRaceTests-\(UUID())"))
        return RebrabSectionController(context: context, hider: NativeOverflowRoundTwoTests.Hider(), defaults: defaults, ownBundleIDs: ["com.rebrab"])
    }

    /// Runs body with the engine seeing the bar read `read` (begun at `started`) and, per display, an absent-chevron probe memo
    /// that began at the instant given; a display with none has no memo. A warm does nothing.
    private func seeing<R>(
        _ read: MechanismPositionStore.CachedBarRead, started: ContinuousClock.Instant,
        probes: [CGDirectDisplayID: ContinuousClock.Instant], _ body: () throws -> R
    ) rethrows -> R {
        try NativeOverflowSignals.$barRead.withValue({ read }) {
            try NativeOverflowSignals.$barReadStartedAt.withValue({ started }) {
                try NativeOverflowSignals.$probe.withValue({ display in probes[display].map { (NativeOverflowReading.absent, $0) } }) {
                    try NativeOverflowSignals.$lastStampedRead.withValue({ nil }) {
                        try NativeOverflowSignals.$warm.withValue({ _ in }, operation: body)
                    }
                }
            }
        }
    }

    @Test("A new agent found inside a two-display refresh discards the whole batch, and a retry takes only evidence from after the reset")
    func aResetInsideARefreshDiscardsTheBatch() throws {
        let appState = AppState()
        let context = AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution())
        let engine = try engine(context: context)
        let presence = appState.nativeOverflowPresence
        let both: Set = [main, other]

        seeing(.read(bar(pid: 1)), started: stale, probes: [main: stale, other: stale]) {
            presence.refresh(displays: both, from: engine)
        }
        #expect(presence.answers[main] == .inactive && presence.answers[other] == .inactive, "before the reset the evidence answers")

        // MenuBarAgent restarted. One display has a memo taken after it, the other's is old.
        seeing(.read(bar(pid: 2)), started: fresh, probes: [main: fresh, other: stale]) {
            presence.refresh(displays: both, from: engine)
            #expect(presence.answers[main] == .unknown, "the batch began before the reset: the display with fresh evidence publishes nothing either")
            #expect(presence.answers[other] == .unknown)
            #expect(presence.evidenceFloor != nil)

            // The queued refresh: the old display's memo is from before the reset, and a retry doesn't take it.
            presence.refresh(displays: both, from: engine)
            #expect(presence.answers[main] == .inactive, "evidence taken after the reset answers")
            #expect(presence.answers[other] == .unknown, "the retry doesn't fall back on the earlier evidence")
        }
        seeing(.read(bar(pid: 2)), started: fresh, probes: [main: fresh, other: fresh]) {
            presence.refresh(displays: both, from: engine)
            #expect(presence.answers[other] == .inactive)
        }
        withExtendedLifetime(context) {}
    }

    @Test("The engine's floor moves when it finds the reset itself, before any evidence is chosen, with no context to tell the presence")
    func theFloorMovesAtTheReset() throws {
        let engine = try engine(context: nil)
        seeing(.read(bar(pid: 1)), started: stale, probes: [main: stale]) {
            #expect(engine.filteredOverflowState(on: main) == .inactive)
        }
        seeing(.read(bar(pid: 2)), started: stale, probes: [main: stale]) {
            #expect(engine.filteredOverflowState(on: main) == .unknown, "the new agent's read and the memo are older than the reset")
        }
    }

    @Test("A reset the engine found leaves the Under-the-notch copy with no report from before it")
    func theUnderTheNotchCopyAfterTheReset() throws {
        let appState = AppState()
        let context = AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution())
        let engine = try engine(context: context)
        let presence = appState.nativeOverflowPresence
        seeing(.read(bar(pid: 1)), started: stale, probes: [main: stale, other: stale]) {
            presence.refresh(displays: [main], from: engine)
            #expect(presence.answers[main] == .inactive)
        }
        seeing(.read(bar(pid: 2)), started: stale, probes: [main: stale, other: stale]) {
            // A look at another display finds the new agent; the engine's kept report for the first display goes with it.
            _ = engine.filteredOverflowState(on: other)
            presence.refreshAnswers(displays: [main], controller: engine)
            #expect(presence.answers[main] == .unknown, "the copy of what the engine kept before the reset is gone")
        }
        withExtendedLifetime(context) {}
    }

    @MainActor
    private final class Evidence {
        var probeAt: ContinuousClock.Instant
        init(_ probeAt: ContinuousClock.Instant) { self.probeAt = probeAt }
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @Test("The invalidation reaches the engine at once: a look it makes before any presence refresh takes nothing from before")
    func theEngineHearsAtOnce() throws {
        let engine = try engine(context: nil)
        let presence = NativeOverflowPresence()
        seeing(.noRead, started: stale, probes: [main: stale]) {
            presence.refresh(displays: [main], from: engine)
            #expect(presence.answers[main] == .inactive, "before the change the evidence answers")
            presence.didChangeScreens(displays: [main], isSettingsProcess: false)
            #expect(engine.filteredOverflowState(on: main) == .unknown, "the rebalance's own look, with no refresh in between")
        }
    }

    @Test("After an invalidation the engine's own retry, a warm that completes, answers from what it read and reports the change")
    func theEnginesOwnRetry() async throws {
        let context = NativeOverflowRoundTwoTests.Context()
        let engine = try engine(context: context)
        let presence = NativeOverflowPresence()
        let evidence = Evidence(stale)
        let later = fresh
        try await NativeOverflowSignals.$barRead.withValue({ .noRead }) {
            try await NativeOverflowSignals.$barReadStartedAt.withValue({ stale }) {
                try await NativeOverflowSignals.$probe.withValue({ _ in (NativeOverflowReading.absent, evidence.probeAt) }) {
                    try await NativeOverflowSignals.$lastStampedRead.withValue({ nil }) {
                        try await NativeOverflowSignals.$warm.withValue({ _ in evidence.probeAt = later }) {
                            presence.refresh(displays: [main], from: engine)
                            presence.didChangeScreens(displays: [main], isSettingsProcess: false)
                            presence.refresh(displays: [main], from: engine)
                            #expect(presence.answers[main] == .unknown, "nothing from after the change yet")
                            let changes = context.overflowChanges
                            // The look the engine makes itself once its warm has read: no caller refreshes meanwhile.
                            let answered = try await eventually { NativeOverflowPresence.reportedAnswer(of: engine, on: main) == .inactive }
                            #expect(answered, "the warm's own look answered from the new evidence")
                            #expect(context.overflowChanges > changes, "and told the context, which refreshes the presence")
                            presence.refreshAnswers(displays: [main], controller: engine)
                            #expect(presence.answers[main] == .inactive)
                        }
                    }
                }
            }
        }
    }

    @Test("A reset found when the engine kept nothing still starts a new chevron generation, through the context")
    func aResetWithNothingKeptStartsAGeneration() throws {
        let appState = AppState()
        let context = AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution())
        let engine = try engine(context: context)
        seeing(.read(bar(pid: 1)), started: stale, probes: [main: stale]) {
            _ = engine.filteredOverflowState(on: main)
        }
        engine.discardOverflowEvidence(before: .now) // the controller keeps no filter now
        let start = MenuBarItemAXProvider.currentChevronGeneration
        seeing(.read(bar(pid: 2)), started: fresh, probes: [main: fresh]) {
            _ = engine.filteredOverflowState(on: main)
        }
        #expect(MenuBarItemAXProvider.currentChevronGeneration == start + 1)
        withExtendedLifetime(context) {}
    }
}
