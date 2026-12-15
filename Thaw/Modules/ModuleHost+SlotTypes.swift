//
//  ModuleHost+SlotTypes.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

private enum ModuleHostModuleCodingKeys: String, CodingKey {
    case manifest, verdict, state, notice, diskBundleChanged
}

extension ModuleHost {
    /// Immutable positively attributed process owned by one module slot.
    /// Construction enforces positive `(pid, startTime)`, owned attribution, and strict `(canonicalURL, identifier)` binding.
    struct OwnedInstance {
        let identity: ProcessIdentity
        let canonicalURL: URL
        let identifier: String
        let manifest: ModuleManifest
        let ownership: LaunchOwnership
        let process: LaunchedProcess

        init?(
            process: LaunchedProcess,
            canonicalURL: URL,
            manifest: ModuleManifest
        ) {
            let identifier = manifest.identifier
            guard !identifier.isEmpty,
                  process.hasOwnedAttribution,
                  let identity = process.identity,
                  process.matchesOwner(canonicalURL: canonicalURL, identifier: identifier)
            else {
                ModuleHost.reportOwnershipInvariantViolation(
                    "Refused OwnedInstance for unowned or owner-mismatched process pid=\(process.pid) identifier=\(identifier)"
                )
                return nil
            }
            self.identity = identity
            self.canonicalURL = canonicalURL
            self.identifier = identifier
            self.manifest = manifest
            ownership = process.ownership
            self.process = process
        }
    }

    /// Resume-once continuation wrapper carrying each caller's absolute 15 s deadline (Sol B2).
    @MainActor
    final class OnceWaiter {
        private var continuation: CheckedContinuation<Void, Never>?
        let deadline: ContinuousClock.Instant

        init(_ continuation: CheckedContinuation<Void, Never>, deadline: ContinuousClock.Instant) {
            self.continuation = continuation
            self.deadline = deadline
        }

        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }

    struct InstalledBundle: Equatable {
        let canonicalURL: URL
        let manifest: ModuleManifest
        var verdict: ModuleLaunchVerdict
        var revision: UInt64
    }

    struct ForegroundRequest: Equatable {
        let deadline: ContinuousClock.Instant

        func merging(_ other: Self?) -> Self {
            guard let other, other.deadline > deadline else { return self }
            return other
        }

        func active(at now: ContinuousClock.Instant) -> Self? {
            now < deadline ? self : nil
        }
    }

    struct PendingStart: Equatable {
        var foreground: ForegroundRequest?

        func adding(_ request: ForegroundRequest?) -> Self {
            Self(foreground: foreground?.merging(request) ?? request)
        }
    }

    enum StopReason: Equatable {
        case userDisable
        case bundleReplaced
        case bundleRemoved
        case verificationFailed
        case launchTimedOut
        case hostShutdown
    }

    enum LaunchPhase {
        case preflighting
        case queuedSpawn(verifiedCanonicalURL: URL, teamID: String)
        case spawning(verifiedCanonicalURL: URL, teamID: String)
        case verifying(OwnedInstance, teamID: String, isVerified: Bool)
    }

    struct LaunchAttempt {
        let opToken: UInt64
        let catalogRevision: UInt64
        var canonicalURL: URL
        let identifier: String
        let manifest: ModuleManifest
        var foreground: ForegroundRequest?
        var phase: LaunchPhase
        var cancelRequested: Bool
        var cancelOutcome: IdleOutcome
        var cancelReason: StopReason
        var timedOutForCallers: Bool
        var pendingStart: PendingStart?
        let callerDeadline: ContinuousClock.Instant
        var operationTask: Task<Void, Never>?
        var callerTimerTask: Task<Void, Never>?
        var pollTask: Task<Void, Never>?
        var waiters: [OnceWaiter]
        var reopenWaiters: [OnceWaiter]
        var diskChanged: Bool
    }

    struct PendingReopen {
        let opToken: UInt64
        var deadline: ContinuousClock.Instant
        var task: Task<Void, Never>?
        var timerTask: Task<Void, Never>?
        var waiters: [OnceWaiter]
    }

    struct RunningState {
        let instance: OwnedInstance
        var pendingReopen: PendingReopen?
        var notice: SlotNotice?
        var diskChanged: Bool
    }

    /// Phase discriminator stamped onto stop-schedule events so cross-phase ticks/timeouts are ignored (Sol S1, Carbon nit 5).
    enum StopPhaseTag: Equatable {
        case automatic
        case retryAwaitingPoliteQuit
        case retryGrace
        case retryPostForce
    }

    /// Explicit clock phase for stopping so Retry Stop bounds polite-quit wait, 5 s grace from acceptance,
    /// and post-force settlement independently (Sol B3, Carbon 1).
    enum StopPhase: Equatable {
        case automatic(deadline: ContinuousClock.Instant)
        case retryAwaitingPoliteQuit(quitWaitDeadline: ContinuousClock.Instant)
        case retryGrace(acceptedAt: ContinuousClock.Instant, forceAt: ContinuousClock.Instant)
        case retryPostForce(deadline: ContinuousClock.Instant)

        var tag: StopPhaseTag {
            switch self {
            case .automatic: .automatic
            case .retryAwaitingPoliteQuit: .retryAwaitingPoliteQuit
            case .retryGrace: .retryGrace
            case .retryPostForce: .retryPostForce
            }
        }

        var deadline: ContinuousClock.Instant {
            switch self {
            case let .automatic(deadline),
                 let .retryAwaitingPoliteQuit(deadline),
                 let .retryGrace(_, deadline),
                 let .retryPostForce(deadline):
                deadline
            }
        }
    }

    struct StoppingState {
        var stopToken: UInt64
        let instance: OwnedInstance
        var quitSentAt: Date?
        var retryAcceptedQuitAt: ContinuousClock.Instant?
        var escalationSent: Bool
        var isExplicitRetry: Bool
        let showUnresolvedWhileStopping: Bool
        let exitOutcome: IdleOutcome
        let reason: StopReason
        var pendingStart: PendingStart?
        var phase: StopPhase
        var retryTask: Task<Void, Never>?
        var diskChanged: Bool
    }

    struct UnresolvedState {
        let instance: OwnedInstance
        let quitSentAt: Date?
        let exitOutcome: IdleOutcome
        let reason: StopReason
        var pendingStart: PendingStart?
        var diskChanged: Bool
    }

    enum IdleOutcome: Equatable {
        case initial
        case stopped
        case restarting(opToken: UInt64, foreground: ForegroundRequest? = nil)
        case refused(ModuleLaunchVerdict)
        case gaveUp
        case launchFailed
    }

    enum ModuleSlot {
        case idle(outcome: IdleOutcome, restartTask: Task<Void, Never>?, notice: SlotNotice?)
        case launching(LaunchAttempt)
        case running(RunningState)
        case stopping(StoppingState)
        case stopUnresolved(UnresolvedState)

        var activeInstance: OwnedInstance? {
            switch self {
            case .idle: nil
            case let .launching(attempt):
                if case let .verifying(inst, _, _) = attempt.phase { inst } else { nil }
            case let .running(running): running.instance
            case let .stopping(stopping): stopping.instance
            case let .stopUnresolved(unresolved): unresolved.instance
            }
        }

        var activeCanonicalURL: URL? {
            switch self {
            case .idle: nil
            case let .launching(attempt): attempt.canonicalURL
            case let .running(running): running.instance.canonicalURL
            case let .stopping(stopping): stopping.instance.canonicalURL
            case let .stopUnresolved(unresolved): unresolved.instance.canonicalURL
            }
        }

        var isIdle: Bool {
            if case .idle = self { return true }
            return false
        }
    }

    struct SlotRecord {
        var slot: ModuleSlot
        var roleGeneration: UInt64
        var crashes: [Date]
    }

    struct ExitWatch {
        let token: UUID
        let stop: () -> Void
    }

    nonisolated enum State: Equatable, Codable, Sendable {
        case idle
        case refused(ModuleLaunchVerdict)
        case running(pid_t)
        case restarting
        case stopped
        case gaveUp
        case launchFailed
        case stopUnresolved(ProcessIdentity)
    }

    nonisolated struct Module: Equatable, Codable, Sendable {
        let manifest: ModuleManifest?
        let verdict: ModuleLaunchVerdict
        var state: State
        var notice: SlotNotice?
        var diskBundleChanged: Bool

        init(
            manifest: ModuleManifest?,
            verdict: ModuleLaunchVerdict,
            state: State,
            notice: SlotNotice? = nil,
            diskBundleChanged: Bool = false
        ) {
            self.manifest = manifest
            self.verdict = verdict
            self.state = state
            self.notice = notice
            self.diskBundleChanged = diskBundleChanged
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: ModuleHostModuleCodingKeys.self)
            manifest = try container.decodeIfPresent(ModuleManifest.self, forKey: .manifest)
            verdict = try container.decode(ModuleLaunchVerdict.self, forKey: .verdict)
            state = try container.decode(State.self, forKey: .state)
            notice = try container.decodeIfPresent(SlotNotice.self, forKey: .notice)
            diskBundleChanged = try container.decodeIfPresent(Bool.self, forKey: .diskBundleChanged) ?? false
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: ModuleHostModuleCodingKeys.self)
            try container.encodeIfPresent(manifest, forKey: .manifest)
            try container.encode(verdict, forKey: .verdict)
            try container.encode(state, forKey: .state)
            try container.encodeIfPresent(notice, forKey: .notice)
            try container.encode(diskBundleChanged, forKey: .diskBundleChanged)
        }
    }
}
