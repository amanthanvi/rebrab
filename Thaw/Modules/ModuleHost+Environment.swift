//
//  ModuleHost+Environment.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import os
import ThawModuleKit

extension ModuleHost {
    #if DEBUG
    /// A struct, not a bare function, for the reason `Bridging.SpaceEventHandler` gives (#523).
    nonisolated struct OwnershipAssertionFailureHook: Sendable {
        let call: @Sendable (String) -> Void
    }

    /// Test hook for verifying ownership assertions in Debug builds without crashing the test runner.
    nonisolated static let ownershipAssertionFailureHook = OSAllocatedUnfairLock<OwnershipAssertionFailureHook?>(initialState: nil)
    #endif

    nonisolated static func reportOwnershipInvariantViolation(_ message: String) {
        #if DEBUG
        if let hook = ownershipAssertionFailureHook.withLock({ $0 }) {
            hook.call(message)
            return
        }
        assertionFailure(message)
        #endif
    }

    /// Result of re-verifying a module bundle on disk off the main actor just before launching or reopening it.
    nonisolated struct PreLaunchBundleCheck: Equatable, Sendable {
        let manifest: ModuleManifest?
        let verdict: ModuleLaunchVerdict
        let teamID: String?
        let canonicalURL: URL?

        init(
            manifest: ModuleManifest?,
            verdict: ModuleLaunchVerdict,
            teamID: String?,
            canonicalURL: URL? = nil
        ) {
            self.manifest = manifest
            self.verdict = verdict
            self.teamID = teamID
            self.canonicalURL = canonicalURL
        }
    }

    /// Unique kernel process identity (`pid` + positive microsecond `startTime`).
    nonisolated struct ProcessIdentity: Codable, Hashable, Sendable {
        let pid: pid_t
        let startTime: UInt64
    }

    /// Three-state process ownership for a LaunchServices result.
    nonisolated enum LaunchOwnership: Equatable, Sendable {
        case tracked
        case positivelyAttributed
        case unknown
    }

    /// Three-state kernel/process liveness check.
    /// Failed kernel reads, short records, or missing/zero start times are `.unknown`, never `.exited` or `.alive`.
    nonisolated enum ProcessLiveness: Equatable, Sendable {
        case alive
        case exited
        case unknown
    }

    /// Result of verifying a newly launched module process's live signature off the main actor.
    nonisolated enum LaunchedProcessVerification: Equatable, Sendable {
        case verified
        case processExited
        case livenessUnknown
        case untrusted(reason: String)
    }

    /// Outcome of checking whether an unowned process already runs for a module bundle before idle Open.
    nonisolated enum UnownedPresenceResult: Equatable, Sendable {
        case absent
        case present(pid: pid_t)
        case indeterminate
    }

    /// Result of attempting to dispatch a live `'rapp'` Apple Event (Carbon nit 6).
    nonisolated enum ReopenSendAttempt: Equatable, Sendable {
        case notAttempted
        case expired
        case sent
        case sendFailed
    }

    /// Outcome of dispatching a bounded PID-targeted reopen (`'aevt'`/`'rapp'`) on an owned process.
    nonisolated enum ReopenDispatchOutcome: Equatable, Sendable {
        case dispatched
        case exited
        case refused
        case expiredBeforeSend
        case postSendMismatch
    }

    /// Slot-backed user-visible notice projected onto `ModuleHost.Module` and mirrored to Settings.
    nonisolated enum SlotNotice: Codable, Equatable, Sendable {
        case reopenRefused(ModuleLaunchVerdict)
        case reopenUnavailable
        case unmanagedInstancePresent(pid: pid_t?)
        case unownedLaunchReturned(pid: pid_t)
        case stillStarting
        case diskBundleChanged
    }

    /// One-way host lifecycle phase; once draining begins, enrollment snapshots freeze until cleared.
    nonisolated enum HostPhase: Equatable, Sendable {
        case active
        case quittingDrain
        case stopped
    }

    struct LaunchDeadlineExpired: Error {}

    /// Everything the host needs from the system, so tests can replace it.
    struct Environment {
        var listBundles: () -> [URL]
        var readInfo: (URL) -> [String: Any]?
        var teamID: (URL) -> String?
        var ownTeamID: () -> String?
        var verifyBundleBeforeLaunch: @Sendable (_ url: URL) async -> PreLaunchBundleCheck
        var checkUnownedRunning: @Sendable (
            _ canonicalURL: URL,
            _ bundleIdentifier: String,
            _ ownedIdentities: Set<ProcessIdentity>
        ) async -> UnownedPresenceResult = { _, _, _ in .absent }
        var launch: (
            _ url: URL,
            _ createsNewInstance: Bool,
            _ canIssue: () -> Bool
        ) async throws -> LaunchedProcess
        var verifyLaunchedProcess: @Sendable (
            _ process: LaunchedProcess,
            _ expectedCanonicalURL: URL,
            _ expectedBundleID: String,
            _ expectedTeamID: String
        ) async -> LaunchedProcessVerification
        var now: () -> Date
        var monotonicNow: () -> ContinuousClock.Instant = { .now }
        var wait: (TimeInterval) async -> Void
        var launchCallerTimeout: TimeInterval = 15
        var launchLivenessPollInterval: TimeInterval = 0.05
        var retryForceGraceSeconds: TimeInterval = 5
        var retryPostForceSettleSeconds: TimeInterval = 1
        var beforeSpawnDispatch: @MainActor () async -> Void = {}
        var waitForLaunchTimeout: @MainActor (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(for: .seconds(seconds))
        }
        var waitForLaunchPoll: @MainActor (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(for: .seconds(seconds))
        }
        var waitForStopRetry: @MainActor (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(for: .seconds(seconds))
        }
        var stopRetryDelays: [TimeInterval] = [0.1, 0.25, 0.5, 1.0, 2.0]
        var loadEnabled: () -> Set<String>?
        var saveEnabled: (Set<String>) -> Void
        var enabledByDefault: (String) -> Bool
        var watchExit: (_ process: LaunchedProcess, _ onExit: @escaping @MainActor () -> Void) -> () -> Void
        var setScriptsEnabled: @MainActor (Bool) -> Void
        var setScriptsRunning: @MainActor (Bool) -> Void = { _ in }
        var announceHostQuit: @MainActor () -> Void = { ProfileSwitchAnnouncer.announceQuit() }
        /// Starts the authenticated local module event socket (once, in the main app process only).
        var startEventServer: @MainActor () -> Void = {}
        /// Re-verifies the bound socket's `(st_dev, st_ino)` off the main actor before launching or reopening a module.
        var ensureEventSocketIntact: @MainActor () async -> Void = {}
        /// Stops the event socket server at host exit and unlinks its socket if `(dev, ino)` still matches.
        var stopEventServer: @MainActor () -> Void = {}
        /// Closes an active module socket connection without sending `hostQuitting` (e.g. module disabled).
        var disconnectModule: @MainActor (ModuleIdentifier) -> Void = { _ in }
        /// Marks host-side draining (e.g. rejecting inbound `watch-now-playing` during quit).
        var markHostQuitting: @MainActor () -> Void = {}
    }

    /// The running module a launch returned, with ownership, strict owner binding, and fresh-liveness effects.
    nonisolated struct LaunchedProcess: Sendable {
        let pid: pid_t
        let bundleIdentifier: String?
        let bundleURL: URL?
        let ownerURL: URL?
        let ownerIdentifier: String?
        let startTime: UInt64?
        let ownership: LaunchOwnership
        let liveness: @MainActor @Sendable () -> ProcessLiveness
        private let matchesIdentity: @Sendable (ModuleManifest, URL) -> Bool
        private let sendTerminate: @MainActor @Sendable () -> Bool
        private let sendForceTerminate: @MainActor @Sendable () -> Bool
        private let sendReopenEvent: @MainActor @Sendable (() -> Bool) -> ReopenSendAttempt
        private let activateReopenedApp: @MainActor @Sendable () -> Void

        var identity: ProcessIdentity? {
            guard pid > 0, let startTime, startTime > 0 else { return nil }
            return ProcessIdentity(pid: pid, startTime: startTime)
        }

        var hasOwnedAttribution: Bool {
            (ownership == .tracked || ownership == .positivelyAttributed) && identity != nil
        }

        /// Strict owner comparison (Ruling 9): requires non-nil, non-empty bound `ownerIdentifier` and canonical `ownerURL`.
        func matchesOwner(canonicalURL: URL, identifier: String) -> Bool {
            guard let ownerURL,
                  let ownerIdentifier,
                  !ownerIdentifier.isEmpty,
                  ownerIdentifier == identifier
            else {
                return false
            }
            return ModuleHost.rawFilePath(of: ownerURL) == ModuleHost.rawFilePath(of: canonicalURL)
        }

        private var hasStrictBoundOwner: Bool {
            guard let ownerURL, let ownerIdentifier else { return false }
            return matchesOwner(canonicalURL: ownerURL, identifier: ownerIdentifier)
        }

        init<Application: Sendable>(
            pid: pid_t,
            bundleIdentifier: String?,
            bundleURL: URL?,
            ownerURL: URL? = nil,
            ownerIdentifier: String? = nil,
            startTime: UInt64?,
            ownership: LaunchOwnership,
            application: Application,
            lookup: @escaping @MainActor @Sendable () -> Application?,
            matches: @escaping @MainActor @Sendable (Application, Application) -> Bool,
            terminate: @escaping @MainActor @Sendable (Application) -> Bool,
            forceTerminate: (@MainActor @Sendable (Application) -> Bool)? = nil,
            reopen: (@MainActor @Sendable (Application) -> Bool)? = nil,
            reopenAttempt: (@MainActor @Sendable (Application, () -> Bool) -> ReopenSendAttempt)? = nil,
            activate: (@MainActor @Sendable (Application) -> Void)? = nil,
            liveness: (@MainActor @Sendable () -> ProcessLiveness)? = nil
        ) {
            let validStartTime = startTime.flatMap { $0 > 0 ? $0 : nil }
            let effectiveOwnership: LaunchOwnership = validStartTime != nil ? ownership : .unknown
            self.pid = pid
            self.bundleIdentifier = bundleIdentifier
            self.bundleURL = bundleURL
            self.ownerURL = ownerURL
            self.ownerIdentifier = ownerIdentifier
            self.startTime = validStartTime
            self.ownership = effectiveOwnership
            let effectiveLiveness: @MainActor @Sendable () -> ProcessLiveness = liveness ?? {
                guard pid > 0, validStartTime != nil else { return .unknown }
                guard let current = lookup() else { return .exited }
                return matches(current, application) ? .alive : .exited
            }
            self.liveness = effectiveLiveness
            matchesIdentity = { manifest, expectedURL in
                guard bundleIdentifier == manifest.bundleIdentifier, let bundleURL else { return false }
                let resolvedBundlePath = ModuleHost.canonicalRealPath(of: bundleURL).map(ModuleHost.rawFilePath(of:))
                    ?? ModuleHost.rawFilePath(of: bundleURL.resolvingSymlinksInPath())
                return resolvedBundlePath == ModuleHost.rawFilePath(of: expectedURL)
            }
            sendTerminate = {
                guard let current = lookup(), matches(current, application) else { return false }
                return terminate(application)
            }
            sendForceTerminate = {
                guard let current = lookup(), matches(current, application) else { return false }
                return (forceTerminate ?? terminate)(application)
            }
            sendReopenEvent = { canCommitSend in
                guard let current = lookup(), matches(current, application) else { return .notAttempted }
                if let reopenAttempt {
                    return reopenAttempt(current, canCommitSend)
                }
                guard let reopen else { return .notAttempted }
                guard canCommitSend() else { return .expired }
                return reopen(current) ? .sent : .sendFailed
            }
            activateReopenedApp = {
                guard let activate, let current = lookup(), matches(current, application) else { return }
                activate(application)
            }
        }

        private init(
            copying other: LaunchedProcess,
            ownerURL: URL,
            ownerIdentifier: String
        ) {
            pid = other.pid
            bundleIdentifier = other.bundleIdentifier
            bundleURL = other.bundleURL
            self.ownerURL = ownerURL
            self.ownerIdentifier = ownerIdentifier
            startTime = other.startTime
            ownership = other.ownership
            liveness = other.liveness
            matchesIdentity = other.matchesIdentity
            sendTerminate = other.sendTerminate
            sendForceTerminate = other.sendForceTerminate
            sendReopenEvent = other.sendReopenEvent
            activateReopenedApp = other.activateReopenedApp
        }

        func bindingOwner(canonicalURL: URL, identifier: String) -> LaunchedProcess {
            LaunchedProcess(copying: self, ownerURL: canonicalURL, ownerIdentifier: identifier)
        }

        func matches(_ manifest: ModuleManifest, atCanonicalURL url: URL) -> Bool {
            matchesIdentity(manifest, url)
        }

        /// Unconditionally verifies strict ownership, bound owner, and fresh `.alive` liveness before signalling.
        @MainActor
        @discardableResult
        func requestTermination() -> Bool {
            guard hasOwnedAttribution, hasStrictBoundOwner else {
                ModuleHost.reportOwnershipInvariantViolation(
                    "Refused requestTermination for unowned or unbound process pid=\(pid) ownership=\(ownership)"
                )
                return false
            }
            guard liveness() == .alive else { return false }
            return sendTerminate()
        }

        /// Force-termination effect; unconditionally verifies strict ownership, bound owner, and fresh `.alive` liveness.
        @MainActor
        @discardableResult
        func requestForceTermination() -> Bool {
            guard hasOwnedAttribution, hasStrictBoundOwner else {
                ModuleHost.reportOwnershipInvariantViolation(
                    "Refused requestForceTermination for unowned or unbound process pid=\(pid) ownership=\(ownership)"
                )
                return false
            }
            guard liveness() == .alive else { return false }
            return sendForceTerminate()
        }

        /// Reopens an owned running instance: verifies ownership + fresh `.alive` immediately BEFORE and AFTER `'rapp'`.
        /// Re-checks `canCommitSend` right before `'rapp'` dispatch (after synchronous liveness); once the send commits,
        /// samples post-send identity and activates only when still `.alive` (Amendment 3, Sol B2, Sol S1).
        @MainActor
        func requestReopen(canCommitSend: () -> Bool = { true }) -> ReopenDispatchOutcome {
            guard hasOwnedAttribution, hasStrictBoundOwner else {
                ModuleHost.reportOwnershipInvariantViolation(
                    "Refused requestReopen for unowned or unbound process pid=\(pid) ownership=\(ownership)"
                )
                return .refused
            }
            switch liveness() {
            case .exited:
                return .exited
            case .unknown:
                return .refused
            case .alive:
                break
            }
            guard canCommitSend() else { return .expiredBeforeSend }
            let send = sendReopenEvent(canCommitSend)
            switch send {
            case .expired:
                return .expiredBeforeSend
            case .notAttempted:
                return .refused
            case .sent, .sendFailed:
                // Sample identity after every attempted send, handling mismatch before error.
                guard liveness() == .alive else { return .postSendMismatch }
                guard send == .sent else { return .refused }
                activateReopenedApp()
                return .dispatched
            }
        }
    }
}
