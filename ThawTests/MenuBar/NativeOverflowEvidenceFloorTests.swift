//
//  NativeOverflowEvidenceFloorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SB-011: a display change or an engine reset marks every answer "can't tell", and only evidence taken after it, a bar read
/// or a probe that began at or after the invalidation, answers again: not a retained report, not the probe's memo, not the
/// store's cached read, not the "Under the notch" page's copy. The settings process, which has no engine, is left alone.
@MainActor
@Suite("Evidence from before an invalidation answers nothing", .serialized, .scratchDefaults, .timeLimit(.minutes(5)))
struct NativeOverflowEvidenceFloorTests {
    private let main = CGMainDisplayID()
    private let stale = ContinuousClock.now - .seconds(60)
    private let fresh = ContinuousClock.now + .seconds(60)

    @MainActor
    private final class Counter {
        var value = 0
    }

    private func controller() throws -> RebrabSectionController {
        let defaults = try #require(UserDefaults(suiteName: "NativeOverflowEvidenceFloorTests-\(UUID())"))
        return RebrabSectionController(context: nil, hider: NativeOverflowRoundTwoTests.Hider(), defaults: defaults, ownBundleIDs: ["com.rebrab"])
    }

    /// Runs body with the engine seeing a failed bar read that began at `read` and a probe memo of an absent chevron that began at
    /// `probe`; a warm only counts.
    private func seeing<R>(read: ContinuousClock.Instant, probe: ContinuousClock.Instant, warmed: Counter = Counter(), _ body: () throws -> R) rethrows -> R {
        try NativeOverflowSignals.$barRead.withValue({ .noRead }) {
            try NativeOverflowSignals.$barReadStartedAt.withValue({ read }) {
                try NativeOverflowSignals.$probe.withValue({ _ in (NativeOverflowReading.absent, probe) }) {
                    try NativeOverflowSignals.$lastStampedRead.withValue({ nil }) {
                        try NativeOverflowSignals.$warm.withValue({ _ in warmed.value += 1 }, operation: body)
                    }
                }
            }
        }
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @Test("After an invalidation a stale probe memo answers nothing, and the kept report goes with it; a memo taken after answers")
    func aStaleMemoAnswersNothing() throws {
        let engine = try controller()
        let presence = NativeOverflowPresence()
        seeing(read: stale, probe: stale) {
            presence.refresh(displays: [main], from: engine)
            #expect(presence.answers[main] == .inactive, "before the invalidation the old evidence answers")
        }
        presence.didChangeScreens(displays: [main], isSettingsProcess: false)
        #expect(presence.answers[main] == .unknown)
        seeing(read: fresh, probe: stale) {
            presence.refresh(displays: [main], from: engine)
            #expect(presence.answers[main] == .unknown, "a memo from before the change, and no report kept from it, says nothing")
        }
        seeing(read: fresh, probe: fresh) {
            presence.refresh(displays: [main], from: engine)
            #expect(presence.answers[main] == .inactive, "evidence taken after the change answers")
        }
    }

    @Test("After an invalidation a cached bar read from before it is no read: the engine warms for a new one")
    func aStaleBarReadStartsAWarm() async throws {
        let engine = try controller()
        let presence = NativeOverflowPresence()
        presence.didChangeScreens(displays: [main], isSettingsProcess: false)
        let warmed = Counter()
        seeing(read: stale, probe: fresh, warmed: warmed) {
            presence.refresh(displays: [main], from: engine)
        }
        let didWarm = try await eventually { warmed.value >= 1 }
        #expect(didWarm, "the read from before the change is not the answer")
        let current = try controller()
        let quiet = Counter()
        seeing(read: fresh, probe: fresh, warmed: quiet) {
            presence.refresh(displays: [main], from: current)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(quiet.value == 0, "a read taken after the change needs no warm")
    }

    @Test("A stale bar read that speaks for the display is refused too: the probe taken after the change answers, not the read")
    func aStaleReadThatSpeaksIsRefused() throws {
        let bounds = CGDisplayBounds(main)
        let roomy = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 33), items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: bounds.maxX - 160, y: bounds.minY, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 0),
        ])
        let chevron = CGRect(x: bounds.maxX - 300, y: bounds.minY, width: 18, height: 30)
        func answer(readStartedAt: ContinuousClock.Instant) throws -> NativeOverflow.State? {
            let engine = try controller()
            let presence = NativeOverflowPresence()
            presence.didChangeScreens(displays: [main], isSettingsProcess: false)
            return NativeOverflowSignals.$barRead.withValue({ .read(roomy) }) {
                NativeOverflowSignals.$barReadStartedAt.withValue({ readStartedAt }) {
                    NativeOverflowSignals.$probe.withValue({ _ in (NativeOverflowReading.present([chevron]), fresh) }) {
                        NativeOverflowSignals.$lastStampedRead.withValue({ nil }) {
                            NativeOverflowSignals.$warm.withValue({ _ in }) {
                                presence.refresh(displays: [main], from: engine)
                                return presence.answers[main]
                            }
                        }
                    }
                }
            }
        }
        #expect(try answer(readStartedAt: fresh) == .inactive, "a read taken after the change decides, as it speaks for the display")
        #expect(try answer(readStartedAt: stale) == .active(controls: [chevron]), "a read from before it decides nothing")
    }

    @Test("The Under-the-notch page's copy of the answers doesn't carry a report from before the invalidation either")
    func theUnderTheNotchCopyIsNotKept() throws {
        let engine = try controller()
        let presence = NativeOverflowPresence()
        seeing(read: stale, probe: stale) {
            #expect(engine.filteredOverflowState(on: main) == .inactive)
        }
        #expect(NativeOverflowPresence.reportedAnswer(of: engine, on: main) == .inactive)
        presence.didChangeScreens(displays: [main], isSettingsProcess: false)
        presence.refreshAnswers(displays: [main], controller: engine)
        #expect(presence.answers[main] == .unknown, "the engine's kept report was dropped with the invalidation")
    }

    @Test("In the settings process, which has no engine, a display change or an engine reset leaves the answers and the evidence alone")
    func theSettingsProcessIsLeftAlone() {
        let presence = NativeOverflowPresence()
        presence.didChangeScreens(displays: [main], isSettingsProcess: true)
        #expect(presence.answers.isEmpty && presence.evidenceFloor == nil)
        presence.didResetEngine(displays: [main], isSettingsProcess: true)
        #expect(presence.answers.isEmpty && presence.evidenceFloor == nil)
        presence.didChangeScreens(displays: [main], isSettingsProcess: false)
        #expect(presence.answers[main] == .unknown && presence.evidenceFloor != nil)
    }

    @Test("An engine reset or a display change starts a new chevron-sweep generation; in the settings process it doesn't")
    func anInvalidationStartsANewSweepGeneration() {
        let presence = NativeOverflowPresence()
        let start = MenuBarItemAXProvider.currentChevronGeneration
        presence.didChangeScreens(displays: [main], isSettingsProcess: true)
        presence.didResetEngine(displays: [main], isSettingsProcess: true)
        #expect(MenuBarItemAXProvider.currentChevronGeneration == start)
        presence.didChangeScreens(displays: [main], isSettingsProcess: false)
        #expect(MenuBarItemAXProvider.currentChevronGeneration == start + 1)
        presence.didResetEngine(displays: [main], isSettingsProcess: false)
        #expect(MenuBarItemAXProvider.currentChevronGeneration == start + 2)
    }

    @Test("An engine reset marks every answer unknown, under the same rule")
    func anEngineResetMarksTheAnswers() {
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [main], state: { _ in .inactive })
        presence.didResetEngine(displays: [main], isSettingsProcess: false)
        #expect(presence.answers[main] == .unknown)
        #expect(presence.evidenceFloor != nil)
    }

    @Test("The app's context marks the answers when the controller reports a reset")
    func theContextMarksTheAnswers() {
        let appState = AppState()
        appState.nativeOverflowPresence.refresh(displays: [main], state: { _ in .inactive })
        AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution()).nativeOverflowWasReset()
        #expect(appState.nativeOverflowPresence.answers[main] == .unknown)
    }

    @Test("A MenuBarAgent restart marks the answers unknown before it does anything else")
    func aRestartMarksTheAnswers() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "NativeOverflowEvidenceFloorTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        let session = MenuBarControlSession(mechanism: MenuBarMechanism(testing: control))
        let appState = AppState()
        session.start(controller: try controller(), appState: appState)
        defer { session.stopResilience() }
        appState.nativeOverflowPresence.refresh(displays: [main], state: { _ in .inactive })
        session.noteMenuBarAgentRestarted()
        #expect(appState.nativeOverflowPresence.answers[main] == .unknown)
        #expect(appState.nativeOverflowPresence.evidenceFloor != nil)
        if let task = session.restartTask { await task.value }
    }

    @Test("The screen-parameters notification, which the presence listens for itself, marks its answers")
    func theNotificationMarksTheAnswers() async throws {
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [main], state: { _ in .inactive })
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let marked = try await eventually { presence.answers[main] == .unknown }
        #expect(marked)
        withExtendedLifetime(presence) {}
    }
}
