//
//  ControlCommandDispatchTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import SwiftUI
import Testing
@testable import Thaw

/// What a Control Center command runs once its Darwin notification arrives. The action and the HUD are
/// recorders and the app state is a fresh one, so nothing on the live menu bar changes.
@MainActor
@Suite("Control command dispatch", .serialized, .scratchDefaults, .revealFitPinned)
struct ControlCommandDispatchTests {
    private final class Recorder {
        var actions: [HotkeyAction] = []
        var symbols: [String] = []
    }

    private final class NoOpHider: SectionHiding {
        var unavailableReason: String?
        var isPerApp = false
        var perAppHidden: Set<String> = []
        var perAppUntracked: Set<String> = []
        var perAppChangedExternally: Set<String> = []
        func userWantsHidden(_: Set<String>) {}
        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome { .applied(plan) }
    }

    private func dispatch(
        _ name: String,
        appState: AppState?,
        recorder: Recorder,
        perform: ((HotkeyAction, AppState) -> Void)? = nil
    ) {
        ControlCommandObserver.dispatch(
            name,
            appState: appState,
            perform: perform ?? { action, _ in recorder.actions.append(action) },
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )
    }

    private func makeLiveHiddenApp(
        locking: [MenuBarSectionName] = []
    ) throws -> (appState: AppState, section: MenuBarSection, script: RevealLockScript) {
        // Without the pin a reveal reads the live bar's overflow, which fails these tests only while it is active.
        try #require(MenuBarSection.capacityForTesting != nil, "this suite runs with .revealFitPinned")
        let defaults = try RevealLockFixture.defaults()
        let script = RevealLockScript()
        let clock = RevealLockClock()
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: locking)
        let appState = AppState()
        appState.menuBarManager.sectionController = RebrabSectionController(context: nil, hider: NoOpHider(), defaults: defaults)
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        for section in appState.menuBarManager.sections {
            section.attachForTesting(appState)
        }
        let section = try #require(appState.menuBarManager.section(withName: .hidden))
        return (appState, section, script)
    }

    @Test("A name that isn't one of the commands runs nothing")
    func unknownNameIsDropped() {
        let recorder = Recorder()
        dispatch("com.example.unrelated", appState: AppState(), recorder: recorder)
        #expect(recorder.actions.isEmpty)
        #expect(recorder.symbols.isEmpty)
    }

    @Test("A control command for another build identity runs nothing")
    func anotherBuildCommandIsDropped() {
        let recorder = Recorder()
        let otherID = Constants.bundleIdentifier == "com.amanthanvi.rebrab" ? "com.amanthanvi.rebrab-test" : "com.amanthanvi.rebrab"
        let appState = AppState()
        dispatch("\(otherID).control.toggle-hidden", appState: appState, recorder: recorder)
        dispatch("\(otherID).control.toggle-zen", appState: appState, recorder: recorder)
        #expect(recorder.actions.isEmpty)
        #expect(recorder.symbols.isEmpty)
    }

    @Test("A command that arrives before the app state exists runs nothing")
    func commandWithoutAppStateIsDropped() {
        let recorder = Recorder()
        dispatch(ControlCommandObserver.Command.toggleHidden.notificationName, appState: nil, recorder: recorder)
        #expect(recorder.actions.isEmpty)
    }

    @Test("The real unlocked hidden-section toggle confirms show and hide on the production path")
    func toggleHiddenConfirms() throws {
        let (appState, section, _) = try makeLiveHiddenApp()
        let recorder = Recorder()

        // Real production unlocked path (no perform override): hidden -> shown confirms "Items shown".
        ControlCommandObserver.dispatch(
            ControlCommandObserver.Command.toggleHidden.notificationName,
            appState: appState,
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )
        #expect(!section.isHidden)
        #expect(recorder.symbols == ["eye"])

        // Real production unlocked path: shown -> hidden confirms "Items hidden".
        ControlCommandObserver.dispatch(
            ControlCommandObserver.Command.toggleHidden.notificationName,
            appState: appState,
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )
        #expect(section.isHidden)
        #expect(recorder.symbols == ["eye", "eye.slash"])
    }

    @Test("Two Control Center presses sharing one reveal prompt produce exactly one confirmation on grant")
    func twoControlCenterPressesSharingOnePromptConfirmOnce() async throws {
        defer { ControlCommandObserver.resetPendingConfirmationsForTesting() }
        let (appState, section, script) = try makeLiveHiddenApp(locking: [.hidden])
        script.holdsDialog = true
        let recorder = Recorder()

        ControlCommandObserver.dispatch(
            ControlCommandObserver.Command.toggleHidden.notificationName,
            appState: appState,
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )
        await RevealLockFixture.yield { script.asked == 1 }

        // Second press joins the same reveal-lock prompt instead of dropping the first press's real transition.
        ControlCommandObserver.dispatch(
            ControlCommandObserver.Command.toggleHidden.notificationName,
            appState: appState,
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )
        await mainActorQueueDrained()
        #expect(script.asked == 1)
        #expect(section.isHidden)
        #expect(recorder.symbols.isEmpty)

        script.release(.granted)
        await ControlCommandObserver.waitForPendingConfirmation()
        #expect(!section.isHidden)
        #expect(recorder.symbols == ["eye"], "two presses sharing one grant must confirm once, never zero or twice")
    }

    @Test("A locked hidden section never flashes Items shown before authentication and shows nothing on cancel")
    func lockedToggleShowsNothingWhenCancelled() async throws {
        defer { ControlCommandObserver.resetPendingConfirmationsForTesting() }
        let (appState, section, script) = try makeLiveHiddenApp(locking: [.hidden])
        script.holdsDialog = true
        let recorder = Recorder()

        ControlCommandObserver.dispatch(
            ControlCommandObserver.Command.toggleHidden.notificationName,
            appState: appState,
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )

        await RevealLockFixture.yield { script.asked == 1 }
        #expect(script.asked == 1)
        #expect(section.isHidden)
        #expect(recorder.symbols.isEmpty, "must not flash Items shown while authentication is pending")

        script.release(.cancelled)
        await ControlCommandObserver.waitForPendingConfirmation()
        #expect(section.isHidden)
        #expect(recorder.symbols.isEmpty, "cancelled prompt must not show Items shown")
    }

    @Test("A locked hidden section confirms Items shown only after authentication succeeds")
    func lockedToggleConfirmsAfterAuthenticationSucceeds() async throws {
        defer { ControlCommandObserver.resetPendingConfirmationsForTesting() }
        let (appState, section, script) = try makeLiveHiddenApp(locking: [.hidden])
        script.holdsDialog = true
        let recorder = Recorder()

        ControlCommandObserver.dispatch(
            ControlCommandObserver.Command.toggleHidden.notificationName,
            appState: appState,
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )

        await RevealLockFixture.yield { script.asked == 1 }
        #expect(script.asked == 1)
        #expect(recorder.symbols.isEmpty, "must not flash Items shown before unlock succeeds")

        script.release(.granted)
        await ControlCommandObserver.waitForPendingConfirmation()
        #expect(!section.isHidden)
        #expect(recorder.symbols == ["eye"])
    }

    @Test("A reveal queued behind a cancelled lock-off prompt confirms only when its own prompt succeeds")
    func lockedToggleQueuedBehindCancelledTurnOffConfirmsWhenGranted() async throws {
        defer { ControlCommandObserver.resetPendingConfirmationsForTesting() }
        let (appState, section, script) = try makeLiveHiddenApp(locking: [.hidden])
        script.holdsDialog = true
        let recorder = Recorder()

        let turnOff = Task { await appState.menuBarManager.revealGate.mayTurnOff() }
        await RevealLockFixture.yield { script.asked == 1 }
        #expect(script.asked == 1)

        ControlCommandObserver.dispatch(
            ControlCommandObserver.Command.toggleHidden.notificationName,
            appState: appState,
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )
        await mainActorQueueDrained()
        #expect(recorder.symbols.isEmpty)
        #expect(section.isHidden)

        // Cancelling the lock-off prompt clears isAsking briefly before the reveal raises its own prompt.
        script.release(.cancelled)
        let turnedOff = await turnOff.value
        #expect(!turnedOff)
        await RevealLockFixture.yield { script.asked == 2 }
        #expect(script.asked == 2)
        #expect(section.isHidden)
        #expect(recorder.symbols.isEmpty, "must wait for the reveal's own prompt, not the cancelled lock-off prompt")

        script.release(.granted)
        await ControlCommandObserver.waitForPendingConfirmation()
        #expect(!section.isHidden)
        #expect(recorder.symbols == ["eye"])
    }

    @Test("A reveal queued behind a cancelled lock-off prompt shows no confirmation when its own prompt is denied")
    func lockedToggleQueuedBehindCancelledTurnOffShowsNothingWhenDenied() async throws {
        defer { ControlCommandObserver.resetPendingConfirmationsForTesting() }
        let (appState, section, script) = try makeLiveHiddenApp(locking: [.hidden])
        script.holdsDialog = true
        let recorder = Recorder()

        let turnOff = Task { await appState.menuBarManager.revealGate.mayTurnOff() }
        await RevealLockFixture.yield { script.asked == 1 }

        ControlCommandObserver.dispatch(
            ControlCommandObserver.Command.toggleHidden.notificationName,
            appState: appState,
            showHUD: { symbol, _ in recorder.symbols.append(symbol) }
        )
        await mainActorQueueDrained()

        script.release(.cancelled)
        _ = await turnOff.value
        await RevealLockFixture.yield { script.asked == 2 }
        #expect(recorder.symbols.isEmpty)

        script.release(.cancelled)
        await ControlCommandObserver.waitForPendingConfirmation()
        #expect(section.isHidden)
        #expect(recorder.symbols.isEmpty)
    }

    /// MB-REV-016: any process can post the command, so during Zen it only hides.
    @Test("During Zen the hidden-section toggle shows nothing and says Zen is on; with Hidden out it still hides")
    func toggleHiddenDuringZen() throws {
        let appState = AppState()
        let controller = RecordingSectionController()
        appState.menuBarManager.sectionController = controller
        let section = try #require(appState.menuBarManager.section(withName: .hidden))
        section.attachForTesting(appState)
        appState.menuBarManager.toggleZenMode()
        let recorder = Recorder()

        dispatch(ControlCommandObserver.Command.toggleHidden.notificationName, appState: appState, recorder: recorder)
        #expect(controller.shownSections.isEmpty, "the reveal is refused")
        #expect(recorder.symbols == ["moon.zzz.fill"])

        // Hidden out: the toggle hides it through the production path (#421's dispatch). The fake's hide doesn't flip
        // isHidden, so the hide's own confirmation isn't covered here; toggleHiddenConfirms covers it.
        controller.hiddenSections = [.alwaysHidden]
        let hidesBefore = controller.hideCount
        dispatch(ControlCommandObserver.Command.toggleHidden.notificationName, appState: appState, recorder: recorder)
        #expect(controller.hideCount == hidesBefore + 1, "hiding is allowed")
        #expect(controller.shownSections.isEmpty)
        #expect(recorder.symbols.filter { $0 == "moon.zzz.fill" }.count == 1, "no second Zen HUD")
        #expect(!recorder.symbols.contains("eye"), "nothing was shown")
        appState.menuBarManager.toggleZenMode()
    }

    @Test("While hiding is unavailable the hidden-section toggle says so instead of claiming a change")
    func toggleHiddenReportsUnavailable() {
        let appState = AppState()
        #expect(!appState.menuBarManager.sectionController.isHidingAvailable)
        let recorder = Recorder()

        dispatch(ControlCommandObserver.Command.toggleHidden.notificationName, appState: appState, recorder: recorder)

        #expect(recorder.symbols == ["eye.trianglebadge.exclamationmark"])
        #expect(!recorder.symbols.contains("eye") && !recorder.symbols.contains("eye.slash"))
    }

    @Test("The zen toggle runs its action and leaves the confirmation to it")
    func toggleZenHasNoExtraHUD() {
        let recorder = Recorder()
        dispatch(ControlCommandObserver.Command.toggleZen.notificationName, appState: AppState(), recorder: recorder)
        #expect(recorder.actions == [.toggleZenMode])
        #expect(recorder.symbols.isEmpty)
    }
}
