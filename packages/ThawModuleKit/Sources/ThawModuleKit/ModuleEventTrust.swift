//
//  ModuleEventTrust.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// Monotonic enrollment generation bound to a role's live module URL and tracked process identity.
/// Never reuses a value across URL replacement, disable/re-enable, stop, or process restart.
public struct ModuleEnrollmentGeneration: Equatable, Hashable, Sendable {
    public let roleGeneration: UInt64
    public let trackedPID: pid_t?
    public let trackedStartTime: UInt64?

    public init(roleGeneration: UInt64, trackedPID: pid_t? = nil, trackedStartTime: UInt64? = nil) {
        self.roleGeneration = roleGeneration
        self.trackedPID = trackedPID
        self.trackedStartTime = trackedStartTime
    }
}

/// Non-blocking enrollment status for a module role read from `ModuleEventServer`'s I/O queue.
/// Distinguishes host quit draining (ordinary sends suppressed, live peers kept open for `hostQuitting`)
/// from disabled, refused, or replaced enrollments (immediately rejected and closed).
public enum RoleEnrollmentStatus: Equatable, Sendable {
    case active(ModuleEnrollmentGeneration)
    case quittingDrain(ModuleEnrollmentGeneration)
    case unavailable
}

/// Host-side live enrollment snapshot for a single module role.
public struct HostPeerEnrollment: Equatable, Sendable {
    public struct TrackedProcess: Equatable, Sendable {
        public let pid: pid_t
        public let startTime: UInt64?
        public let bundleURL: URL
        public let enrollmentGeneration: ModuleEnrollmentGeneration

        public init(
            pid: pid_t,
            startTime: UInt64?,
            bundleURL: URL,
            enrollmentGeneration: ModuleEnrollmentGeneration = ModuleEnrollmentGeneration(roleGeneration: 0)
        ) {
            self.pid = pid
            self.startTime = startTime
            self.bundleURL = bundleURL
            self.enrollmentGeneration = enrollmentGeneration
        }
    }

    public var isEnabled: Bool
    public var trackedProcess: TrackedProcess?
    public var bundledModuleURL: URL?
    public var enrollmentGeneration: ModuleEnrollmentGeneration

    public init(
        isEnabled: Bool,
        trackedProcess: TrackedProcess?,
        bundledModuleURL: URL?,
        enrollmentGeneration: ModuleEnrollmentGeneration = ModuleEnrollmentGeneration(roleGeneration: 0)
    ) {
        self.isEnabled = isEnabled
        self.trackedProcess = trackedProcess
        self.bundledModuleURL = bundledModuleURL
        self.enrollmentGeneration = trackedProcess?.enrollmentGeneration ?? enrollmentGeneration
    }
}

/// Pure authentication decisions for the host (`ModuleEventServer`) and module (`ModuleEventClient`)
/// sides of the local socket channel.
public enum ModuleEventTrust {
    public enum Decision: Equatable, Sendable {
        case allow(ModuleIdentifier)
        case deny(String)
    }

    public enum ClientDecision: Equatable, Sendable {
        case allow(HostIncarnation)
        case deny(String)
    }

    /// Production host trust policy: strictly team-only, requiring matching UID, audit session, valid
    /// Apple-anchored code signature for the host's own team, exact `<hostBundleID>.module.<role>` bundle ID,
    /// `isEnabled == true` for EVERY role, and binding to either the host-tracked `(pid, startTime, bundleURL)`
    /// or the bundled `<host>/Contents/Library/Modules/<Module>.app` copy when no other tracked PID is active.
    public static func evaluateHostPeer(
        peer: AnchoredTeam.PeerIdentity,
        peerStartTime: UInt64?,
        ownSigning: AnchoredTeam.OwnSigning,
        ownBundleIdentifier: String,
        ownUID: uid_t,
        ownAuditSession: au_asid_t,
        enrollment: (ModuleIdentifier) -> HostPeerEnrollment
    ) -> Decision {
        guard case let .team(ownTeam) = ownSigning else {
            return .deny("host-not-team-signed")
        }
        guard peer.pid > 0, peer.euid == ownUID, peer.asid == ownAuditSession else {
            return .deny("peer-process-boundary-mismatch")
        }
        guard peer.isCodeValid, peer.team == ownTeam else {
            return .deny(peer.refusalReason ?? "peer-team-mismatch")
        }
        guard let role = moduleRole(forBundleIdentifier: peer.bundleIdentifier, hostBundleIdentifier: ownBundleIdentifier) else {
            return .deny("peer-bundle-id-mismatch")
        }
        guard let peerURL = peer.bundleURL else {
            return .deny("peer-bundle-url-missing")
        }
        let state = enrollment(role)
        return evaluateEnrollment(
            peer: peer,
            peerStartTime: peerStartTime,
            peerURL: peerURL,
            role: role,
            state: state
        )
    }

    private static func evaluateEnrollment(
        peer: AnchoredTeam.PeerIdentity,
        peerStartTime: UInt64?,
        peerURL: URL,
        role: ModuleIdentifier,
        state: HostPeerEnrollment
    ) -> Decision {
        guard state.isEnabled else {
            return .deny("module-disabled")
        }
        if let tracked = state.trackedProcess {
            guard peer.pid == tracked.pid else {
                return .deny("peer-pid-mismatch-with-tracked")
            }
            if let trackedStart = tracked.startTime, let peerStartTime, trackedStart != peerStartTime {
                return .deny("peer-start-time-mismatch")
            }
            guard ModuleHostAddress.samePlace(peerURL, tracked.bundleURL) else {
                return .deny("peer-bundle-url-mismatch-with-tracked")
            }
            return .allow(role)
        }
        guard let bundledURL = state.bundledModuleURL, ModuleHostAddress.samePlace(peerURL, bundledURL) else {
            return .deny("peer-not-bundled-copy")
        }
        return .allow(role)
    }

    public static func moduleRole(forBundleIdentifier bundleID: String?, hostBundleIdentifier: String) -> ModuleIdentifier? {
        guard let bundleID else { return nil }
        let prefix = "\(hostBundleIdentifier)\(ModuleLaunchEnvironment.moduleBundleSeparator)"
        guard bundleID.hasPrefix(prefix) else { return nil }
        return ModuleIdentifier(rawValue: String(bundleID.dropFirst(prefix.count)))
    }

    /// Production client trust policy: verifies UID, audit session, valid code signature, host bundle ID,
    /// `THAW_HOST_PID` when set, enclosing app URL when bundled, and `ModuleHostAddress.trusts`.
    public static func evaluateClientHost(
        peer: AnchoredTeam.PeerIdentity,
        peerStartTime: UInt64?,
        hostBundleIdentifier: String,
        expectedHostPID: pid_t?,
        moduleBundleURL: URL?,
        ownSigning: AnchoredTeam.OwnSigning,
        ownUID: uid_t,
        ownAuditSession: au_asid_t
    ) -> ClientDecision {
        guard peer.pid > 0, peer.euid == ownUID, peer.asid == ownAuditSession else {
            return .deny("host-process-boundary-mismatch")
        }
        if let expectedHostPID, peer.pid != expectedHostPID {
            return .deny("host-pid-mismatch")
        }
        guard peer.isCodeValid else {
            return .deny(peer.refusalReason ?? "host-signature-invalid")
        }
        guard peer.bundleIdentifier == hostBundleIdentifier else {
            return .deny("host-bundle-id-mismatch")
        }
        let enclosing = moduleBundleURL.flatMap(ModuleHostAddress.enclosingAppURL(ofModuleAt:))
        if let enclosing {
            guard let peerURL = peer.bundleURL, ModuleHostAddress.samePlace(peerURL, enclosing) else {
                return .deny("host-not-enclosing-app")
            }
        }
        let trusted = ModuleHostAddress.trusts(ownSigning, hostIsEnclosingApp: enclosing != nil) { peer.team }
        guard trusted else {
            return .deny("host-team-untrusted")
        }
        return .allow(HostIncarnation(pid: peer.pid, startTime: peerStartTime, pidVersion: peer.pidVersion))
    }
}
