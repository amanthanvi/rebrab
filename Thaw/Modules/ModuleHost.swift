//
//  ModuleHost.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Observation
import os
import ThawModuleKit

/// Launches the installed modules the user switched on that pass ``ModuleLaunchRules``,
/// and restarts them when they quit on their own.
/// Every module's lifecycle is governed by one `@MainActor` slot (`slots[identifier]`)
/// updated solely through ``transition(_:on:)``.
@MainActor
@Observable
final class ModuleHost {
    nonisolated static let diagLog = DiagLog(category: "ModuleHost")

    /// Derived display projection of installed and active modules, keyed by bundle URL.
    private(set) var modules: [URL: Module] = [:]

    /// The identifiers of the modules switched on (persisted user intent).
    private(set) var enabledIdentifiers: Set<String> = []

    /// Called with a module's bundle ID whenever a verified running or launched instance exits or stops.
    @ObservationIgnored var onModuleQuit: ((String) -> Void)?

    /// How the settings process reaches the app, and nil in the app.
    @ObservationIgnored var remote: () -> SettingsRemote? = { SettingsRemote.current }

    /// Whether the app's modules have arrived, in the settings process.
    private(set) var hasMirrored = false

    /// One-way host lifecycle phase (`.active -> .quittingDrain -> .stopped`).
    private(set) var hostPhase: HostPhase = .active
    var isShuttingDown: Bool { hostPhase != .active }
    /// True once host quit draining begins; refuses late `apply-profile` launcher requests and new peer enrollment.
    var isHostQuitting: Bool { isShuttingDown }

    @ObservationIgnored let environment: Environment
    @ObservationIgnored let restartPolicy: ModuleRestartPolicy
    /// Single source of truth for every module's lifecycle, keyed by frozen identifier.
    @ObservationIgnored var slots: [String: SlotRecord] = [:]
    /// Discovered disk catalog keyed by admitted identifier (affects only idle / next starts).
    @ObservationIgnored var installed: [String: InstalledBundle] = [:]
    /// Discovered bundles lacking a readable manifest identifier (cannot launch; displayed as refused).
    @ObservationIgnored var unidentifiedBundles: [URL: Module] = [:]
    /// Active OS process-exit watches, keyed strictly by full `(pid, startTime)` identity.
    @ObservationIgnored var exitWatches: [ProcessIdentity: ExitWatch] = [:]
    @ObservationIgnored private var isObservingTerminations = false
    @ObservationIgnored var isEventServerStarted = false
    /// Non-blocking snapshot of eligible roles -> enrollment status for `ModuleEventServer` I/O checks.
    @ObservationIgnored let enrollmentStatusLock = OSAllocatedUnfairLock(
        initialState: [ModuleIdentifier: RoleEnrollmentStatus]()
    )
    @ObservationIgnored private var hasLoadedEnabled = false
    @ObservationIgnored private var nextOpTokenCounter: UInt64 = 0
    @ObservationIgnored var nextRoleGeneration: UInt64 = 0
    @ObservationIgnored var catalogRevision: UInt64 = 0
    @ObservationIgnored var withheldPaths: Set<String> = []
    @ObservationIgnored var lastScriptsBacklogEnabled: Bool?
    @ObservationIgnored var lastScriptsRunning: Bool?
    @ObservationIgnored private(set) var hasAnnouncedHostQuit = false

    init(environment: Environment, restartPolicy: ModuleRestartPolicy = ModuleRestartPolicy()) {
        self.environment = environment
        self.restartPolicy = restartPolicy
        if let saved = environment.loadEnabled() {
            enabledIdentifiers = saved
            hasLoadedEnabled = true
        }
    }

    // MARK: Public Actions

    /// Starts the Spaces reporter and the module event socket once; each module's exit is watched by exact
    /// `(pid, startTime)` identity.
    func startObservingTerminations(spaceChanges: SpaceChanges, reporter: SpaceReporter = .shared) {
        guard !isObservingTerminations else { return }
        isObservingTerminations = true
        if remote() == nil {
            // Keep startup profile hooks for a saved enable choice before the first bundle scan.
            applyScriptsBacklog(hostPhase == .active && isEnabled(.scripts))
            reporter.start(changes: spaceChanges)
        }
        // Before any module starts, so the Scripts module's first `ready` is heard.
        startEventServer()
    }

    /// Rereads the Modules folder. Active non-idle slots keep their frozen identity and are never displaced.
    func refresh() {
        if forwards(.refresh) { return }
        applyRefresh()
    }

    /// Switches a module on or off, saves the choice, and routes start/stop through the slot reducer.
    func setEnabled(_ enabled: Bool, identifier: String) async {
        if forwards(.setEnabled(enabled, identifier: identifier)) { return }
        persistEnabled(enabled, identifier: identifier)
        Self.diagLog.info("Module \(Self.moduleLogToken(identifier)) switched \(enabled ? "on" : "off")")
        guard installed[identifier] != nil || slots[identifier] != nil else {
            Self.diagLog.warning("Module \(Self.moduleLogToken(identifier)) is not installed")
            return
        }
        if enabled {
            await requestStart(identifier: identifier, showWindow: false, enableIfNeeded: false)
        } else {
            transition(identifier, on: .stopRequested(reason: .userDisable))
        }
    }

    /// Stops the module owning `url` (resolving frozen active slots before disk metadata).
    func stop(_ url: URL) {
        guard remote() == nil else { return }
        guard let identifier = resolveIdentifier(for: url) else { return }
        transition(identifier, on: .stopRequested(reason: .userDisable))
    }

    /// Explicit user Retry Stop bound to an exact `(identifier, ProcessIdentity)`.
    /// Never changes `enabledIdentifiers` and never acts on a mismatched or newer instance.
    func retryUnresolvedStop(identifier: String, identity: ProcessIdentity) async {
        if let remote = remote() {
            let request = ModulesLink.RetryStop(identifier: identifier, identity: identity)
            if let refreshed: ModulesLink.State = try? await remote.request(
                ModulesLink.retryStop,
                request,
                patience: .seconds(5)
            ) {
                mirror(modules: refreshed.modulesByURL, enabledIdentifiers: Set(refreshed.enabled))
            }
            return
        }
        transition(identifier, on: .retryStopRequested(identity: identity))
    }

    /// Marks the host draining, announces quit once before any stop effect, and stops all active owned instances cleanly.
    /// The event socket closes last, and the enrollment map is cleared even if no quit broadcast ran.
    func stopAll() {
        guard remote() == nil else { return }
        beginHostQuitAnnouncement()
        reduceHostShutdown()
        environment.stopEventServer()
        clearEnrollmentAfterQuitBroadcast()
    }

    /// Transitions the host into quitting drain and broadcasts `hostQuitting` once before any stop effect (Sol B5, Carbon 2).
    func beginHostQuitAnnouncement() {
        guard remote() == nil else { return }
        prepareForHostQuit()
        announceHostQuitIfNeeded()
    }

    /// Broadcasts `hostQuitting` at most once (after `prepareForHostQuit()`).
    func announceHostQuitIfNeeded() {
        guard remote() == nil, !hasAnnouncedHostQuit else { return }
        hasAnnouncedHostQuit = true
        environment.announceHostQuit()
    }

    /// Begins one-way host quit draining: cancels restarts/preflights/queued spawns and disables Scripts backlog
    /// without sending any stop signal to owned verifying or running instances yet (Sol B5).
    /// Live peers move to `.quittingDrain` before any slot transition, and the map stays frozen until
    /// the quit broadcast is queued (#423 Sol 3, Opus S-1 / S-2).
    func prepareForHostQuit() {
        guard remote() == nil, hostPhase == .active else { return }
        hostPhase = .quittingDrain
        publishEnrollmentSnapshot(draining: true)
        updateScriptsBacklog()
        environment.markHostQuitting()
        for identifier in Array(slots.keys) {
            transition(identifier, on: .hostQuitPrepared)
        }
    }

    /// Routes an observed process exit by exact `(pid, startTime)` identity into the owning slot.
    func moduleDidTerminate(identity: ProcessIdentity) async {
        guard let identifier = slotIdentifier(owning: identity) else {
            stopExitWatch(for: identity)
            return
        }
        transition(identifier, on: .processExited(identity: identity))
    }

    // MARK: Single Reducer Entrypoint

    enum SlotEvent {
        case startRequested(
            foreground: ForegroundRequest? = nil,
            enableIfNeeded: Bool = false,
            waiters: [OnceWaiter] = []
        )
        case preflightCompleted(opToken: UInt64, check: PreLaunchBundleCheck)
        case launchReturned(opToken: UInt64, process: LaunchedProcess)
        case launchThrew(opToken: UInt64, error: any Error)
        case verificationCompleted(
            opToken: UInt64,
            identity: ProcessIdentity,
            result: LaunchedProcessVerification
        )
        case launchLivenessPollTick(opToken: UInt64, identity: ProcessIdentity)
        case launchCallerTimedOut(opToken: UInt64)
        case reopenPreflightCompleted(
            opToken: UInt64,
            identity: ProcessIdentity,
            check: PreLaunchBundleCheck,
            unownedMatch: UnownedPresenceResult = .absent
        )
        case reopenTimedOut(opToken: UInt64, identity: ProcessIdentity)
        case stopRequested(reason: StopReason)
        case retryStopRequested(identity: ProcessIdentity)
        case stopTick(stopToken: UInt64, phase: StopPhaseTag, identity: ProcessIdentity)
        case stopTimedOut(stopToken: UInt64, phase: StopPhaseTag, identity: ProcessIdentity)
        case processExited(identity: ProcessIdentity)
        case restartTimerFired(opToken: UInt64)
        case hostQuitPrepared
    }

    func transition(_ identifier: String, on event: SlotEvent) {
        if transitionLaunchOrReopen(identifier, on: event) { return }
        transitionStopOrLifecycle(identifier, on: event)
    }
}

extension ModuleHost {
    private func transitionLaunchOrReopen(_ identifier: String, on event: SlotEvent) -> Bool {
        switch event {
        case let .startRequested(foreground, enableIfNeeded, waiters):
            reduceStartRequested(
                identifier: identifier,
                foreground: foreground,
                enableIfNeeded: enableIfNeeded,
                waiters: waiters
            )
        case let .preflightCompleted(opToken, check):
            reducePreflightCompleted(identifier: identifier, opToken: opToken, check: check)
        case let .launchReturned(opToken, process):
            reduceLaunchReturned(identifier: identifier, opToken: opToken, process: process)
        case let .launchThrew(opToken, error):
            reduceLaunchThrew(identifier: identifier, opToken: opToken, error: error)
        case let .verificationCompleted(opToken, identity, result):
            reduceVerificationCompleted(identifier: identifier, opToken: opToken, identity: identity, result: result)
        case let .launchLivenessPollTick(opToken, identity):
            reduceLaunchLivenessPollTick(identifier: identifier, opToken: opToken, identity: identity)
        case let .launchCallerTimedOut(opToken):
            reduceLaunchCallerTimedOut(identifier: identifier, opToken: opToken)
        case let .reopenPreflightCompleted(opToken, identity, check, unownedMatch):
            reduceReopenPreflightCompleted(identifier: identifier, opToken: opToken, identity: identity, check: check, unownedMatch: unownedMatch)
        case let .reopenTimedOut(opToken, identity):
            reduceReopenTimedOut(identifier: identifier, opToken: opToken, identity: identity)
        default:
            return false
        }
        return true
    }

    private func transitionStopOrLifecycle(_ identifier: String, on event: SlotEvent) {
        switch event {
        case let .stopRequested(reason):
            reduceStopRequested(identifier: identifier, reason: reason)
        case let .retryStopRequested(identity):
            reduceRetryStopRequested(identifier: identifier, targetIdentity: identity)
        case let .stopTick(stopToken, phase, identity):
            reduceStopTick(identifier: identifier, stopToken: stopToken, phase: phase, identity: identity)
        case let .stopTimedOut(stopToken, phase, identity):
            reduceStopTimedOut(identifier: identifier, stopToken: stopToken, phase: phase, identity: identity)
        case let .processExited(identity):
            reduceProcessExited(identifier: identifier, identity: identity)
        case let .restartTimerFired(opToken):
            reduceRestartTimerFired(identifier: identifier, opToken: opToken)
        case .hostQuitPrepared:
            reduceHostQuitPrepared(identifier: identifier)
        default:
            break
        }
    }

    // MARK: Shared Bookkeeping Helpers

    func nextOpToken() -> UInt64 {
        nextOpTokenCounter += 1
        return nextOpTokenCounter
    }

    func nextGeneration() -> UInt64 {
        nextRoleGeneration += 1
        return nextRoleGeneration
    }

    func nextCatalogRevision() -> UInt64 {
        catalogRevision &+= 1
        return catalogRevision
    }

    nonisolated static func remainingSeconds(
        until deadline: ContinuousClock.Instant,
        from now: ContinuousClock.Instant
    ) -> TimeInterval {
        let delta = deadline - now
        let comps = delta.components
        let seconds = Double(comps.seconds) + Double(comps.attoseconds) / 1e18
        return max(0, seconds)
    }

    func persistEnabled(_ enabled: Bool, identifier: String) {
        if enabled {
            enabledIdentifiers.insert(identifier)
        } else {
            enabledIdentifiers.remove(identifier)
        }
        environment.saveEnabled(enabledIdentifiers)
        syncDerivedState()
    }

    func loadEnabledIfNeeded() {
        guard !hasLoadedEnabled else { return }
        hasLoadedEnabled = true
        if let saved = environment.loadEnabled() {
            enabledIdentifiers = saved
            return
        }
        let identifiers = installed.keys
        enabledIdentifiers = Set(identifiers.filter(environment.enabledByDefault))
        environment.saveEnabled(enabledIdentifiers)
    }

    func ensureSlotRecord(for identifier: String) -> SlotRecord {
        if let existing = slots[identifier] {
            return existing
        }
        let fresh = SlotRecord(
            slot: .idle(outcome: .initial, restartTask: nil, notice: nil),
            roleGeneration: nextGeneration(),
            crashes: []
        )
        slots[identifier] = fresh
        return fresh
    }

    func updateModulesCache(_ nextModules: [URL: Module]) {
        modules = nextModules
    }

    func setHostPhaseStopped() {
        hostPhase = .stopped
    }

    /// Takes the modules and switches as the app has them, for the settings child process.
    func mirror(modules: [URL: Module], enabledIdentifiers: Set<String>) {
        self.modules = modules
        self.enabledIdentifiers = enabledIdentifiers
        hasMirrored = true
    }
}
