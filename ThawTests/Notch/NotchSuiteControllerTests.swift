//
//  NotchSuiteControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import SwiftUI
import Testing
@testable import Thaw

/// What the fake modules saw.
@MainActor
private final class FakeRecorder {
    var contexts: [ModuleID: NotchModuleContext] = [:]
    var started: [ModuleID] = []
    var stopped: [ModuleID] = []
    var permissionAnswers: [ModuleID: Bool] = [:]
    var permissionTasks: [ModuleID: Task<Void, Never>] = [:]
    /// Every permission request that reached the controller's stand-in.
    var requested: [NotchPermission] = []
}

/// Stands in for the 30 s marker wait: every wait returns once the test releases the clock,
/// or when its task is cancelled, so no test depends on how fast the runner is.
@MainActor
private final class MarkerClock {
    private var isReleased = false
    /// Pending waits, oldest first: tasks on the main actor reach their waits in the order
    /// they were made.
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    /// Tests waiting for a number of waits to be pending.
    private var arrivals: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func wait() async {
        guard !isReleased else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isReleased || Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters.append((id, continuation))
                    let ready = arrivals.filter { $0.count <= waiters.count }
                    arrivals.removeAll { $0.count <= waiters.count }
                    ready.forEach { $0.continuation.resume() }
                }
            }
        } onCancel: {
            Task { @MainActor in self.resume(id) }
        }
    }

    /// Returns once `count` waits are pending, so a test acts only after the code under test
    /// has reached its wait.
    func pending(_ count: Int) async {
        guard waiters.count < count else { return }
        await withCheckedContinuation { arrivals.append((count, $0)) }
    }

    /// Ends the waits pending now; later waits still wait.
    func releasePending() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.continuation.resume() }
    }

    /// Ends the oldest pending wait only.
    func releaseOldest() {
        guard !waiters.isEmpty else { return }
        waiters.removeFirst().continuation.resume()
    }

    func release() {
        isReleased = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.continuation.resume() }
    }

    private func resume(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume()
    }
}

private struct StartFailure: Error {}

/// A module that publishes and asks for Location inside start, as a real one may.
@MainActor
private final class FakeModule: NotchModule {
    /// One widget for the tray's Widgets page, named `<id>.wide`.
    var trayWidgets: [NotchTrayWidget] {
        [NotchTrayWidget(key: "wide", title: "Wide", systemImage: "circle") { _ in AnyView(EmptyView()) }]
    }

    static let moduleID: ModuleID = "fake"
    let id: ModuleID
    let permissions: [NotchPermission] = [.location]
    private let recorder: FakeRecorder
    private let throwsOnStart: Bool

    init(id: ModuleID, recorder: FakeRecorder, throwsOnStart: Bool = false) {
        self.id = id
        self.recorder = recorder
        self.throwsOnStart = throwsOnStart
    }

    func start(context: NotchModuleContext) throws {
        recorder.contexts[id] = context
        recorder.started.append(id)
        context.publish(Activity(id: context.activityID("live"), createdAt: Date()))
        if throwsOnStart {
            throw StartFailure()
        }
        let id = id
        let recorder = recorder
        recorder.permissionTasks[id] = Task { @MainActor in
            recorder.permissionAnswers[id] = await context.requestPermission(.location)
        }
    }

    func stop() {
        recorder.stopped.append(id)
    }

}

@MainActor
@Suite(.serialized, .scratchDefaults)
struct NotchSuiteControllerTests {
    private let suiteName = "NotchSuiteControllerTests.\(UUID().uuidString)"
    private let recorder = FakeRecorder()
    private let clock = MarkerClock()

    private var store: UserDefaults {
        UserDefaults(suiteName: suiteName)!
    }

    private func entry(_ id: ModuleID, throwsOnStart: Bool = false) -> NotchModuleEntry {
        let recorder = recorder
        return NotchModuleEntry(
            type: FakeModule.self,
            name: "Fake",
            summary: "Fake",
            systemImage: "circle",
            hasLanded: true,
            make: { FakeModule(id: id, recorder: recorder, throwsOnStart: throwsOnStart) }
        )
    }

    /// The entries carry one type, so their IDs come from the instances; the controller
    /// matches them by the IDs the registry lists.
    private func controller(
        _ ids: [ModuleID],
        enabled: Set<ModuleID>? = nil,
        throwing: Set<ModuleID> = [],
        launchID: String = UUID().uuidString,
        focusQuiet: NotchFocusQuiet = NotchFocusQuiet { false }
    ) -> NotchSuiteController {
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        settings.enabledModules = enabled ?? Set(ids)
        let entries = ids.map { id in IdentifiedEntry(id: id, base: entry(id, throwsOnStart: throwing.contains(id))).entry }
        let controller = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: launchID),
            modules: entries,
            markerWait: { [clock] in await clock.wait() },
            screens: { [] },
            usesSystemPermissions: false,
            focusQuiet: focusQuiet
        )
        let recorder = recorder
        controller.permissionStatus = { _ in .unknown }
        controller.requestPermission = { @MainActor permission in
            recorder.requested.append(permission)
            return true
        }
        return controller
    }

    private func cleanUp() {
        store.removePersistentDomain(forName: suiteName)
    }

    @Test("Without a module or page, a saved switch, reload and imported profile leave the suite dormant")
    func unavailableSuite() {
        defer { cleanUp() }
        store.set(true, forKey: NotchSettings.Key.isEnabled.rawValue)
        store.set(true, forKey: NotchSettings.Key.showsUnderTheNotch.rawValue)
        store.set(["weather"], forKey: NotchSettings.Key.enabledModules.rawValue)
        store.set(0.8, forKey: NotchSettings.Key.hoverDelay.rawValue)
        let controller = NotchSuiteController(
            settings: NotchSettings(store: store),
            safeMode: NotchSafeMode(store: store),
            modules: [],
            offersUnderTheNotch: false,
            screens: { [] },
            usesSystemPermissions: false
        )
        let state = AppState()
        controller.performSetup(with: state)
        defer { controller.prepareForTermination() }
        #expect(!controller.isRunning)
        #expect(controller.island == nil)
        controller.settings.reload()
        controller.applyNotchProfilePart(NotchProfilePart(
            suite: ["NotchHoverDelay": .number(0), "NotchEnabledModules": .strings(["calendar"])],
            modules: [:]
        ))
        controller.apply()
        #expect(!controller.isRunning)
        #expect(controller.island == nil)
        #expect(controller.hotkeyActions.isEmpty)
        #expect(controller.menuCommands.isEmpty)
        #expect(controller.trayPages.isEmpty)
        #expect(controller.observers.isEmpty)
        #expect(controller.settings.hoverDelay == 0.8)
        #expect(controller.settings.enabledModules == ["weather"])
        #expect(store.bool(forKey: NotchSettings.Key.isEnabled.rawValue))
        #expect(store.bool(forKey: NotchSettings.Key.showsUnderTheNotch.rawValue))
    }

    private func markers() -> [String] {
        store.dictionaryRepresentation().keys.filter { $0.hasPrefix("notch.") && $0.hasSuffix(".starting") }.sorted()
    }

    @Test("A module hears the Mac's network go and come back through the controller, and nothing once it is stopped")
    func networkRoute() throws {
        defer { cleanUp() }
        let controller = controller(["alpha"])
        var route: (@MainActor (Bool) -> Void)?
        var observed = 0
        var stopped = 0
        controller.observeNetworkRoute = { handler in
            route = handler
            observed += 1
            return { stopped += 1 }
        }
        controller.startForTesting()
        let context = try #require(recorder.contexts["alpha"])
        #expect(observed == 0, "nothing listens until a module asks")
        var told: [Bool] = []
        let stop = context.observeNetworkRoute { told.append($0) }
        #expect(observed == 1)
        route?(false)
        route?(true)
        #expect(told == [false, true])
        stop()
        #expect(stopped == 1)
        controller.stopModule("alpha")
        route?(false)
        #expect(told == [false, true], "a report already on its way to a stopped module")
        _ = context.observeNetworkRoute { told.append($0) }
        #expect(observed == 1, "a stopped module's context starts no listener")
    }

    @Test("A module publishes and asks for a declared permission inside start")
    func registeredBeforeStart() async throws {
        defer { cleanUp() }
        let controller = controller(["alpha"])
        controller.startForTesting()
        #expect(controller.running["alpha"] != nil)
        #expect(controller.store.activities.keys.contains(ActivityID(module: "alpha", key: "live")))
        await recorder.permissionTasks["alpha"]?.value
        #expect(recorder.permissionAnswers["alpha"] == true)
    }

    @Test("A start that throws turns the module off and drops what it published")
    func throwingStart() {
        defer { cleanUp() }
        let controller = controller(["alpha"], throwing: ["alpha"])
        controller.startForTesting()
        #expect(controller.running["alpha"] == nil)
        #expect(controller.failedModules.contains("alpha"))
        #expect(recorder.stopped == ["alpha"])
        #expect(controller.safeMode.record.failedToStart.contains("alpha"))
        #expect(controller.store.activities.isEmpty)
        #expect(markers().isEmpty)
    }

    @Test("A module's marker stays for the delay, then clears")
    func markerClears() async throws {
        defer { cleanUp() }
        let controller = controller(["alpha"])
        controller.startForTesting()
        #expect(controller.safeMode.isMarked("alpha"))
        clock.release()
        await controller.markerClears["alpha"]?.value
        #expect(!controller.safeMode.isMarked("alpha"))
    }

    @Test("After a crash, a struck module starts alone and the rest wait for its marker to clear")
    func stagedStart() async throws {
        defer { cleanUp() }
        store.set("last", forKey: NotchSafeMode.lastLaunchKey)
        store.set("last", forKey: NotchSafeMode.markerKey("beta"))
        let controller = controller(["alpha", "beta", "gamma"], enabled: ["alpha", "beta"])
        controller.startForTesting()
        #expect(controller.running.keys.sorted() == ["beta"], "The struck module starts at once, alone")
        // A module turned on meanwhile waits too.
        controller.settings.setModule("gamma", enabled: true)
        controller.syncModules()
        #expect(controller.running.keys.sorted() == ["beta"])
        let staging = try #require(controller.stagingTask)
        clock.release()
        await staging.value
        #expect(controller.running.keys.sorted() == ["alpha", "beta", "gamma"])
        #expect(controller.stagingTask == nil)
        #expect(!controller.safeMode.hasStrike("beta"))
    }

    @Test("Staging stopped partway leaves the struck module staged for the next start")
    func cancelledStagingStaysStaged() async throws {
        defer { cleanUp() }
        store.set("last", forKey: NotchSafeMode.lastLaunchKey)
        store.set("last", forKey: NotchSafeMode.markerKey("beta"))
        let controller = controller(["alpha", "beta"])
        controller.startForTesting()
        let staging = try #require(controller.stagingTask)
        // Stopping the suite cancels the staging and the module's marker wait.
        controller.prepareForTermination()
        await staging.value
        #expect(controller.safeMode.hasStrike("beta"))
        #expect(controller.running.isEmpty)
    }

    private func survivingMarkers() -> [String: String] {
        store.dictionaryRepresentation().compactMapValues { $0 as? String }.filter { $0.key.hasPrefix("notch.") && $0.key.hasSuffix(".starting") }
    }

    /// Ends a launch as a crash would: the markers it left stay for the next launch, and the
    /// rest of it is tidied up.
    private func crash(_ controller: NotchSuiteController) -> [String: String] {
        let left = survivingMarkers()
        controller.prepareForTermination()
        for (key, value) in left {
            store.set(value, forKey: key)
        }
        return left
    }

    /// A launch of the whole suite through performSetup: the shell starts, then the modules,
    /// which publish as they start. The Island draws on no screen here, so the test stands in
    /// for the panel's show.
    private func launch(_ id: String) -> NotchSuiteController {
        let controller = controller(["alpha", "beta"], launchID: id)
        controller.performSetup(with: AppState())
        #expect(controller.isRunning)
        #expect(!controller.safeMode.isMarked(SafeModeLedger.shell), "The shell's marker clears before any module starts")
        return controller
    }

    @Test("A module that crashes twice is blamed alone; the shell and the suite stay on")
    func moduleCrashSparesTheShell() throws {
        defer { cleanUp() }
        // L1: both modules start and publish; the first panel starts to show and the app dies.
        let first = launch("L1")
        first.island?.onPanelWillShow?(UUID(), [])
        let left = crash(first)
        #expect(left.keys.contains(NotchSafeMode.markerKey(SafeModeLedger.firstShow)))
        #expect(!left.keys.contains(NotchSafeMode.markerKey(SafeModeLedger.shell)))
        // L2 stages the two struck modules and holds every show; the first to start crashes it.
        let second = launch("L2")
        #expect(second.running.keys.sorted() == ["alpha"])
        #expect(second.isHoldingShows)
        #expect(second.island?.isOpeningBlocked() == true, "Nothing opens while shows are held")
        _ = crash(second)
        let third = launch("L3")
        defer { third.prepareForTermination() }
        #expect(third.safeMode.newlyBlamed == ["alpha"], "Not \"several parts\": only the module")
        #expect(!third.safeMode.isShellKeptOff)
        #expect(third.isRunning)
        #expect(third.running.keys.sorted() == ["beta"])
    }

    @Test("A shell that crashes on its first show twice is blamed alone, though modules publish as they start")
    func firstShowCrashBlamesTheShell() async throws {
        defer { cleanUp() }
        // L1: the modules start and publish, and drawing the first panel crashes the app.
        let first = launch("L1")
        first.island?.onPanelWillShow?(UUID(), [])
        _ = crash(first)
        // L2 holds every show until the staged modules have cleared their markers.
        let second = launch("L2")
        #expect(second.isHoldingShows)
        let staging = try #require(second.stagingTask)
        clock.release()
        await staging.value
        #expect(second.running.keys.sorted() == ["alpha", "beta"])
        #expect(!second.isHoldingShows, "Every module is past its start, so the Island shows again")
        #expect(second.island?.isOpeningBlocked() == false)
        // Only now does the first panel show, and the same crash happens with no module marker alive.
        second.island?.onPanelWillShow?(UUID(), [])
        let left = crash(second)
        #expect(left.keys.sorted() == [NotchSafeMode.markerKey(SafeModeLedger.firstShow)])
        let third = controller(["alpha", "beta"], launchID: "L3")
        third.performSetup(with: AppState())
        defer { third.prepareForTermination() }
        #expect(third.safeMode.newlyBlamed == [SafeModeLedger.shell])
        #expect(third.safeMode.isShellKeptOff)
        #expect(!third.safeMode.isKeptOff("alpha"))
        #expect(!third.safeMode.isKeptOff("beta"))
        #expect(!third.isRunning, "A kept-off shell keeps the suite off")
    }

    @Test("A full launch through performSetup keeps the test's permission stand-ins: no real prompt")
    func performSetupKeepsStandIns() async throws {
        defer { cleanUp() }
        let controller = launch("L1")
        defer { controller.prepareForTermination() }
        for task in recorder.permissionTasks.values {
            await task.value
        }
        #expect(recorder.requested == [.location, .location], "Both modules' requests reached the stand-in")
        #expect(recorder.permissionAnswers == ["alpha": true, "beta": true])
        #expect(!controller.usesSystemPermissions)
    }

    @Test("A staged module whose activity the first show draws is blamed for that crash; the shell stays on")
    func drawnModuleCrashBlamesTheModule() async throws {
        defer { cleanUp() }
        // L1: both modules start and publish; the first panel, drawing alpha's activity, crashes.
        let first = launch("L1")
        first.island?.onPanelWillShow?(UUID(), ["alpha"])
        _ = crash(first)
        // L2 stages both, holds shows until they have started, then draws alpha's activity first.
        let second = launch("L2")
        let staging = try #require(second.stagingTask)
        clock.release()
        await staging.value
        #expect(!second.isHoldingShows)
        #expect(!second.safeMode.isMarked("alpha"), "Past its start")
        second.island?.onPanelWillShow?(UUID(), ["alpha"])
        #expect(second.safeMode.isMarked("alpha"), "Drawing alpha's view marks alpha")
        #expect(second.safeMode.isMarked(SafeModeLedger.firstShow))
        let left = crash(second)
        #expect(left.keys.sorted() == [NotchSafeMode.markerKey("alpha"), NotchSafeMode.markerKey(SafeModeLedger.firstShow)])
        let third = controller(["alpha", "beta"], launchID: "L3")
        third.performSetup(with: AppState())
        defer { third.prepareForTermination() }
        #expect(third.safeMode.newlyBlamed == ["alpha"])
        #expect(!third.safeMode.isShellKeptOff)
        #expect(third.isRunning)
        #expect(third.running.keys.sorted() == ["beta"])
    }

    @Test("A replacement module is marked during the first show and cleared with it")
    func replacementDuringFirstShowIsMarked() async {
        defer { cleanUp() }
        let controller = launch("L1")
        defer { controller.prepareForTermination() }
        await clock.pending(2)
        let starts = Array(controller.markerClears.values)
        clock.releasePending()
        for start in starts { await start.value }
        #expect(!controller.safeMode.isMarked("beta"), "Both modules are past startup")

        let orderIn = UUID()
        controller.island?.onPanelWillShow?(orderIn, ["alpha"])
        controller.island?.onPanelWillShow?(orderIn, ["beta"])
        #expect(controller.safeMode.isMarked("alpha"))
        #expect(controller.safeMode.isMarked("beta"))
        #expect(controller.safeMode.isMarked(SafeModeLedger.firstShow))
        controller.island?.onPanelDidShow?(orderIn)
        #expect(!controller.safeMode.isMarked("alpha"))
        #expect(!controller.safeMode.isMarked("beta"))
        #expect(!controller.safeMode.isMarked(SafeModeLedger.firstShow))
    }

    @Test("Finishing one display's first show preserves the other display's markers", arguments: [false, true])
    func overlappingFirstShowsKeepTheirOwnMarkers(withSharedModule: Bool) async throws {
        defer { cleanUp() }
        let controller = launch("L1")
        defer { controller.prepareForTermination() }
        let island = try #require(controller.island)
        await clock.pending(2)
        let starts = Array(controller.markerClears.values)
        clock.releasePending()
        for start in starts { await start.value }

        let firstDisplayOrderIn = UUID()
        let secondDisplayOrderIn = UUID()
        island.onPanelWillShow?(firstDisplayOrderIn, withSharedModule ? ["alpha", "beta"] : ["alpha"])
        island.onPanelWillShow?(secondDisplayOrderIn, ["beta"])
        island.onPanelDidShow?(secondDisplayOrderIn)
        #expect(controller.safeMode.isMarked(SafeModeLedger.firstShow))
        #expect(controller.safeMode.isMarked("alpha"))
        #expect(controller.safeMode.isMarked("beta") == withSharedModule)

        // A replacement or tab on the still-opening display reports the same order-in.
        island.onPanelWillShow?(firstDisplayOrderIn, ["beta"])
        island.onPanelDidShow?(secondDisplayOrderIn)
        #expect(controller.safeMode.isMarked("beta"))
        island.onPanelDidShow?(firstDisplayOrderIn)
        #expect(!controller.safeMode.isMarked("alpha"))
        #expect(!controller.safeMode.isMarked("beta"))
        #expect(!controller.safeMode.isMarked(SafeModeLedger.firstShow))
    }

    @Test("The first show's end clears the markers it stamped, but not a start marker still in its 30 s")
    func firstShowEndClearsItsMarkers() async throws {
        defer { cleanUp() }
        let controller = launch("L1")
        defer { controller.prepareForTermination() }
        // Both modules are in their first 30 s as the first show draws them.
        await clock.pending(2)
        let orderIn = UUID()
        controller.island?.onPanelWillShow?(orderIn, ["alpha", "beta"])
        // alpha's 30 s end mid-show: the show keeps alpha marked until it ends.
        let alphaClear = try #require(controller.markerClears["alpha"])
        clock.releaseOldest()
        await alphaClear.value
        #expect(controller.safeMode.isMarked("alpha"))
        controller.island?.onPanelDidShow?(orderIn)
        #expect(!controller.safeMode.isMarked("alpha"))
        #expect(!controller.safeMode.isMarked(SafeModeLedger.firstShow))
        #expect(controller.safeMode.isMarked("beta"), "beta is still in its first 30 s")
    }

    @Test("Switching the suite off and on mid-hold resumes the hold and its staging")
    func holdSurvivesTheSwitch() async throws {
        defer { cleanUp() }
        let first = launch("L1")
        first.island?.onPanelWillShow?(UUID(), [])
        _ = crash(first)
        // The controller holds its app state weakly; switching back on needs it alive.
        let appState = AppState()
        let second = controller(["alpha", "beta"], launchID: "L2")
        second.performSetup(with: appState)
        defer { second.prepareForTermination() }
        #expect(second.isHoldingShows)
        #expect(second.holdNotice != nil)
        second.settings.isEnabled = false
        second.apply()
        #expect(!second.isRunning)
        #expect(second.holdNotice == nil, "Nothing waits while the suite is off")
        second.settings.isEnabled = true
        second.apply()
        #expect(second.isRunning)
        #expect(second.isHoldingShows, "The interrupted hold resumes")
        #expect(second.island?.isOpeningBlocked() == true)
        #expect(second.running.keys.sorted() == ["alpha"], "Staging starts over with the first struck module")
        let staging = try #require(second.stagingTask)
        clock.release()
        await staging.value
        #expect(!second.isHoldingShows)
        withExtendedLifetime(appState) {}
    }

    @Test("The hold ends when staging does, with an unstaged module still starting")
    func holdEndsWithStaging() async throws {
        defer { cleanUp() }
        // L1 ran alpha alone and died showing its first panel.
        let first = controller(["alpha", "beta"], enabled: ["alpha"], launchID: "L1")
        first.performSetup(with: AppState())
        first.island?.onPanelWillShow?(UUID(), [])
        _ = crash(first)
        // L1's cancelled waits must not count as L2's.
        clock.releasePending()
        // L2 also runs beta, which has no strike.
        let second = controller(["alpha", "beta"], launchID: "L2")
        second.performSetup(with: AppState())
        defer { second.prepareForTermination() }
        #expect(second.isHoldingShows)
        #expect(second.running.keys.sorted() == ["alpha"])
        let staging = try #require(second.stagingTask)
        await clock.pending(1)
        clock.releasePending()
        await staging.value
        #expect(second.running.keys.sorted() == ["alpha", "beta"])
        #expect(second.safeMode.isMarked("beta"), "beta is still in its first 30 s")
        #expect(!second.isHoldingShows, "Only the staged modules' markers matter")
        #expect(second.holdNotice == nil)
    }

    @Test("A stopped module's publishes are dropped and its permission requests refused")
    func stoppedModuleIsInert() async throws {
        defer { cleanUp() }
        let controller = controller(["alpha"])
        controller.startForTesting()
        let context = try #require(recorder.contexts["alpha"])
        controller.settings.setModule("alpha", enabled: false)
        controller.syncModules()
        #expect(recorder.stopped == ["alpha"])
        context.publish(Activity(id: context.activityID("late"), createdAt: Date()))
        #expect(controller.store.activities.isEmpty)
        #expect(await context.requestPermission(.location) == false)
    }

    @Test("A stopped instance can't affect a replacement that has the same module ID")
    func replacementHasNewContext() async throws {
        defer { cleanUp() }
        let controller = controller(["alpha"])
        controller.startForTesting()
        let previous = try #require(recorder.contexts["alpha"])
        let retained = try #require(controller.running["alpha"])
        controller.stopModule("alpha")
        controller.startModule("alpha")
        #expect(controller.running["alpha"] !== retained)
        previous.end(key: "live")
        previous.publish(Activity(id: previous.activityID("stale"), createdAt: Date()))
        #expect(Set(controller.store.activities.keys) == [previous.activityID("live")])
        #expect(await previous.requestPermission(.location) == false)
        #expect(previous.network == nil)
        let current = try #require(recorder.contexts["alpha"])
        current.defaults.set(true, forKey: "owned")
        #expect(store.bool(forKey: "Notch.alpha.owned"))
        controller.prepareForTermination()
    }

    @Test("A running module can't ask for a permission it didn't declare")
    func undeclaredPermissionRefused() async throws {
        defer { cleanUp() }
        let controller = controller(["alpha"])
        controller.startForTesting()
        let context = try #require(recorder.contexts["alpha"])
        #expect(await context.requestPermission(.calendars) == false)
        #expect(await context.requestPermission(.location) == true)
    }

    @Test("A clean quit, or a restart, leaves no markers")
    func terminationClearsMarkers() {
        defer { cleanUp() }
        let controller = controller(["alpha", "beta"])
        controller.startForTesting()
        #expect(!markers().isEmpty)
        controller.prepareForTermination()
        #expect(markers().isEmpty)
        #expect(controller.running.isEmpty)
    }

    @Test("Restarting clears the notch markers before the process exits")
    func restartIsNotACrash() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // The relaunch entry point delegates to AppRelaunch, which must tear down before exiting.
        let source = try String(contentsOf: root.appending(path: "Thaw/App/AppState.swift"), encoding: .utf8)
        let entry = try #require(source.range(of: "func restartSelf()").map { String(source[$0.upperBound...]) })
        #expect(entry.prefix { $0 != "}" }.contains("relaunch.restart(self)"))
        let teardown = try String(contentsOf: root.appending(path: "Thaw/App/AppState+Restart.swift"), encoding: .utf8)
        let body = try #require(teardown.range(of: "func restart(_ state: AppState)").map { String(teardown[$0.upperBound...]) })
        let prepare = try #require(body.range(of: "await state.prepareForRestartExit()"))
        let exit = try #require(body.range(of: "exit(0)"))
        #expect(prepare.lowerBound < exit.lowerBound)
        let restartExit = try #require(teardown.range(of: "func prepareForRestartExit()").map { String(teardown[$0.upperBound...]) })
        #expect(restartExit.contains("notchSuite.prepareForTermination()"))
    }
    @Test("A Focus that quiets the notch leaves only critical activities, and its end brings them back")
    func focusQuietsTheNotch() async {
        defer { cleanUp() }
        let focus = FocusState()
        let controller = controller(["alpha"], focusQuiet: NotchFocusQuiet { focus.quiets })
        controller.startForTesting()
        controller.startQuiet()
        defer { controller.focusQuiet.stop() }
        let passive = ActivityID(module: "alpha", key: "passive")
        let critical = ActivityID(module: "alpha", key: "critical")
        controller.publish(Activity(id: passive, interruption: .passive, createdAt: Date()))
        controller.publish(Activity(id: critical, interruption: .critical, createdAt: Date()))
        await controller.focusQuiet.refresh()
        #expect(controller.store.arbitration.unplaced[passive] != .quieted)

        focus.quiets = true
        await controller.focusQuiet.refresh()
        #expect(controller.focusQuiet.isQuiet)
        #expect(controller.arbitrationInputs.isQuiet)
        #expect(controller.store.arbitration.unplaced[passive] == .quieted, "re-arbitrated at once, not at the next publish")
        #expect(controller.store.arbitration.unplaced[critical] != .quieted)

        focus.quiets = false
        await controller.focusQuiet.refresh()
        #expect(controller.store.arbitration.unplaced[passive] != .quieted)
    }

    @Test("Moving a module stays within the list and writes the whole order")
    func movingAModule() {
        let order: [ModuleID] = ["alpha", "beta", "gamma"]
        #expect(NotchSuiteController.order(order, moving: "gamma", by: -1) == ["alpha", "gamma", "beta"])
        #expect(NotchSuiteController.order(order, moving: "alpha", by: -1) == order, "the first stays first")
        #expect(NotchSuiteController.order(order, moving: "gamma", by: 1) == order, "the last stays last")
        #expect(NotchSuiteController.order(order, moving: "alpha", by: 5) == ["beta", "gamma", "alpha"])
        #expect(NotchSuiteController.order(order, moving: "delta", by: -1) == order)
    }

    @Test("The module order decides which activity takes a full lane, and a move re-arbitrates")
    func theOrderRanksActivities() {
        defer { cleanUp() }
        let controller = controller(["alpha", "beta"])
        controller.startForTesting()
        let alpha = ActivityID(module: "alpha", key: "live")
        let beta = ActivityID(module: "beta", key: "live")
        controller.store.setSurfaces([.notch(id: "notch", leadingEarAvailable: false)], inputs: controller.arbitrationInputs)
        #expect(controller.store.arbitration.activities(in: .trailing, on: "notch") == [alpha])
        #expect(controller.store.arbitration.unplaced[beta] == .laneFull)

        controller.moveModule("beta", by: -1)
        controller.apply()
        #expect(controller.settings.moduleOrder == ["beta", "alpha"])
        #expect(controller.store.arbitration.activities(in: .trailing, on: "notch") == [beta], "beta now ranks first")
        #expect(controller.store.arbitration.unplaced[alpha] == .laneFull)
    }

    @Test("Only a running suite set to follow focus asks for active-display checks")
    func activeDisplayDemand() {
        let suite = controller(["a"])
        defer {
            suite.prepareForTermination()
            cleanUp()
        }
        suite.settings.displayChoice = .followActive
        #expect(!suite.followsActiveDisplay)
        suite.startForTesting()
        #expect(suite.followsActiveDisplay)
        suite.settings.displayChoice = .notchOnly
        #expect(!suite.followsActiveDisplay)
    }

    @Test("The Widgets page shows first once a side names a running module's widget, and stands for that module")
    func widgetsPage() {
        defer { cleanUp() }
        let controller = controller(["alpha", "beta"], enabled: ["alpha"])
        controller.startForTesting()
        #expect(controller.widgetsPage == nil, "no side chosen")
        #expect(controller.trayWidgetChoices.map { $0.name } == ["alpha.wide"], "only running modules offer widgets")

        controller.settings.trayTrailing = NotchTraySlot(widget: "beta.wide")
        #expect(controller.widgetsPage == nil, "a widget whose module is off shows nothing")

        controller.settings.trayLeading = NotchTraySlot(widget: "alpha.wide", style: NotchTrayWidgetStyle(showsGradient: false))
        #expect(controller.widgetsPage?.id == NotchSuiteController.widgetsPageID)
        #expect(controller.trayPages.first?.id == NotchSuiteController.widgetsPageID, "the tray opens on it first")
        #expect(controller.defaultPageChoices.map(\.id) == [NotchSuiteController.widgetsPageID], "modules without pages are not destinations")
        #expect(controller.modulesDrawn(by: [NotchSuiteController.widgetsPageID, "beta"]) == ["alpha", "beta"])
    }

    @Test("The Widgets page reads its sides as it draws, so a change after the tray opened shows")
    func widgetsPageFollowsSettings() throws {
        defer { cleanUp() }
        let controller = controller(["alpha"])
        controller.startForTesting()
        controller.settings.trayLeading = NotchTraySlot(widget: "alpha.wide")
        let page = try #require(controller.widgetsPage)
        #expect(controller.widgetSides.map(\.style.showsControls) == [true])

        controller.settings.trayLeading.style.showsControls = false
        controller.settings.trayTrailing = NotchTraySlot(widget: "alpha.wide")
        #expect(page.id == NotchSuiteController.widgetsPageID)
        #expect(controller.widgetSides.map(\.style.showsControls) == [false, true], "what the open page draws next")
    }

    @Test("A tray side is stored as a dictionary; a wrong type keeps that field's default")
    func traySlotStorage() {
        let slot = NotchTraySlot(widget: "nowPlaying.music", style: NotchTrayWidgetStyle(showsGradient: false, showsSimpleTitle: true, showsControls: false))
        #expect(NotchTraySlot(stored: slot.stored) == slot)
        #expect(NotchTraySlot(stored: nil) == NotchTraySlot(), "none, drawn the default way")
        #expect(NotchTraySlot(stored: ["widget": ""]).widget == nil)
        let odd = NotchTraySlot(stored: ["widget": 3, "gradient": "no", "simpleTitle": true])
        #expect(odd.widget == nil)
        #expect(odd.style == NotchTrayWidgetStyle(showsGradient: true, showsSimpleTitle: true, showsControls: true))
        #expect(NotchTraySlot.name(module: "nowPlaying", key: "music") == "nowPlaying.music")

        let settings = NotchSettings(store: store)
        settings.trayLeading = slot
        #expect(NotchSettings(store: store).trayLeading == slot, "read back")
        #expect(NotchSettings(store: store).trayTrailing == NotchTraySlot())
    }


    @Test("A profile's notch part applies its settings, and turns a module on only through the Settings switch and admission")
    func profileNotchPart() {
        defer { cleanUp() }
        let controller = controller(["alpha", "beta", "gamma"], enabled: ["alpha", "gamma"])
        controller.startForTesting()
        controller.permissionStatus = { _ in .notAsked }
        let part = NotchProfilePart(
            suite: [
                "NotchEnabledModules": .strings(["alpha", "beta"]),
                "NotchModuleOrder": .strings(["beta", "alpha", "gamma"]),
                "NotchSuiteEnabled": .bool(false),
            ],
            modules: [:]
        )

        let skipped = controller.applyNotchProfilePart(part)
        #expect(controller.settings.moduleOrder == ["beta", "alpha", "gamma"])
        #expect(controller.settings.isEnabled, "Use the notch is never a profile's")
        #expect(!controller.settings.isModuleEnabled("beta"), "it would ask for Location: a switch never prompts")
        #expect(skipped.count == 1 && skipped[0].contains("permission"))
        #expect(!controller.settings.isModuleEnabled("gamma"), "turning off goes through")
        #expect(controller.running["gamma"] == nil)

        controller.permissionStatus = { _ in .granted }
        controller.failedModules.insert("alpha")
        controller.settings.setModule("alpha", enabled: false)
        let again = controller.applyNotchProfilePart(part)
        #expect(controller.settings.isModuleEnabled("beta"), "granted, it turns on")
        #expect(!controller.settings.isModuleEnabled("alpha"), "one that failed to start stays off")
        #expect(again.count == 1 && again[0].contains("crash"))
    }

    @Test("A profile can't restart Clipboard History or agent observation, even with prior system grants")
    func privateModulesRequireDirectIntent() {
        defer { cleanUp() }
        let controller = controller(["clipboard", "agents"], enabled: [])
        controller.startForTesting()
        controller.permissionStatus = { _ in .granted }
        let part = NotchProfilePart(suite: ["NotchEnabledModules": .strings(["clipboard", "agents"])], modules: [:])
        #expect(controller.applyNotchProfilePart(part).count == 2)
        #expect(controller.settings.enabledModules.isEmpty)
        #expect(controller.running.isEmpty)
        #expect(recorder.started.isEmpty)
    }

    @Test("A captured hold can return to the tray default while an older profile leaves the hold alone")
    func profileFollowsHold() {
        defer { cleanUp() }
        let controller = controller(["alpha"], enabled: [])
        let following = controller.notchProfilePart()
        controller.settings.clipboardHold = 3
        controller.settings.filesHold = 30
        controller.applyNotchProfilePart(NotchProfilePart(suite: [:], modules: [:]))
        #expect(controller.settings.filesHold == 30)
        #expect(controller.settings.clipboardHold == 3)
        controller.applyNotchProfilePart(following)
        #expect(controller.settings.filesHold == nil)
        #expect(controller.settings.clipboardHold == nil)
    }

    @Test("A profile without a notch part leaves the notch alone")
    func profileWithoutNotchPart() throws {
        defer { cleanUp() }
        let controller = controller(["alpha"], enabled: ["alpha"])
        controller.startForTesting()
        controller.settings.moduleOrder = ["alpha"]
        let old = try JSONDecoder().decode(Profile.self, from: Data("{}".utf8))
        #expect(controller.applyNotchPart(of: old).isEmpty)
        #expect(controller.settings.isModuleEnabled("alpha"))
        #expect(controller.settings.moduleOrder == ["alpha"])
    }
}

/// Gives a registry entry an ID of its own, since the fake modules share one type.
@MainActor
private struct IdentifiedEntry {
    let entry: NotchModuleEntry

    init(id: ModuleID, base: NotchModuleEntry) {
        entry = NotchModuleEntry(
            type: base.type,
            name: base.name,
            summary: base.summary,
            systemImage: base.systemImage,
            hasLanded: true,
            make: base.make,
            id: id
        )
    }
}

/// The system's Focus filter state, as a test sets it.
final class FocusState: @unchecked Sendable {
    var quiets = false
    var fails = false
}
