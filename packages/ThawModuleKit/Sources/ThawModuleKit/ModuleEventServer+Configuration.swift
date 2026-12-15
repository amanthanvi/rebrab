//
//  ModuleEventServer+Configuration.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

public extension ModuleEventServer {
    struct PeerProcessKey: Hashable, Sendable {
        public let role: ModuleIdentifier
        public let pid: pid_t
        public let startTime: UInt64?
        public let pidVersion: Int32
    }

    struct AuthenticatedPeer: Sendable {
        public let role: ModuleIdentifier
        public let identity: AnchoredTeam.PeerIdentity
        public let startTime: UInt64?
        public let enrollmentGeneration: ModuleEnrollmentGeneration

        public init(
            role: ModuleIdentifier,
            identity: AnchoredTeam.PeerIdentity,
            startTime: UInt64?,
            enrollmentGeneration: ModuleEnrollmentGeneration = ModuleEnrollmentGeneration(roleGeneration: 0)
        ) {
            self.role = role
            self.identity = identity
            self.startTime = startTime
            self.enrollmentGeneration = enrollmentGeneration
        }
    }

    enum PeerAuthOutcome: Sendable {
        case allow(AuthenticatedPeer)
        case deny(String)
    }

    /// Evaluates a peer's kernel audit token off the I/O queue and off the main actor.
    typealias PeerAuthenticator = @Sendable (Data) async -> PeerAuthOutcome

    struct Configuration: Sendable {
        public static let defaultMaxOutboundFrames = 64
        public static let defaultMaxOutboundBytes = 128 * 1024

        public var hostBundleIdentifier: String
        public var hostPID: pid_t
        public var applicationSupport: URL
        public var temporaryDirectory: URL?
        public var listenBacklog: Int32
        public var maxPendingConnections: Int
        public var handshakeTimeoutSeconds: TimeInterval
        public var maxOutboundFrames: Int
        public var maxOutboundBytes: Int
        public var bindRetryDelays: [TimeInterval]
        /// Optional non-blocking enrollment lookup for `role`, distinguishing active generation,
        /// host quit draining (ordinary sends dropped while live peers stay open for `hostQuitting`),
        /// and disabled/replaced enrollments. Checked on auth, `ready`, every send, and resumed writes.
        public var currentEnrollmentStatus: (@Sendable (ModuleIdentifier) -> RoleEnrollmentStatus)?
        public var authenticator: PeerAuthenticator

        public init(
            hostBundleIdentifier: String,
            hostPID: pid_t = getpid(),
            applicationSupport: URL = .applicationSupportDirectory,
            temporaryDirectory: URL? = ModuleEventSocketPath.darwinUserTempDirectory(),
            listenBacklog: Int32 = 16,
            maxPendingConnections: Int = 8,
            handshakeTimeoutSeconds: TimeInterval = 5,
            maxOutboundFrames: Int = Configuration.defaultMaxOutboundFrames,
            maxOutboundBytes: Int = Configuration.defaultMaxOutboundBytes,
            bindRetryDelays: [TimeInterval] = [0.5, 1, 2, 4, 8],
            currentEnrollmentStatus: (@Sendable (ModuleIdentifier) -> RoleEnrollmentStatus)? = nil,
            authenticator: @escaping PeerAuthenticator
        ) {
            self.hostBundleIdentifier = hostBundleIdentifier
            self.hostPID = hostPID
            self.applicationSupport = applicationSupport
            self.temporaryDirectory = temporaryDirectory
            self.listenBacklog = listenBacklog
            self.maxPendingConnections = maxPendingConnections
            self.handshakeTimeoutSeconds = handshakeTimeoutSeconds
            self.maxOutboundFrames = maxOutboundFrames
            self.maxOutboundBytes = maxOutboundBytes
            self.bindRetryDelays = bindRetryDelays
            self.currentEnrollmentStatus = currentEnrollmentStatus
            self.authenticator = authenticator
        }

        /// Production team-only authenticator: validates `LOCAL_PEERTOKEN` via `AnchoredTeam.ofAuditToken`,
        /// awaits any in-flight launch slot for the claimed role, and enforces `ModuleEventTrust.evaluateHostPeer`.
        public static func liveAuthenticator(
            hostBundleIdentifier: String,
            ownSigning: @escaping @Sendable () -> AnchoredTeam.OwnSigning = { AnchoredTeam.ofThisProcess() },
            ownUID: uid_t = getuid(),
            ownAuditSession: au_asid_t? = AnchoredTeam.ownAuditSessionID(),
            resolveEnrollment: @escaping @Sendable (ModuleIdentifier) async -> HostPeerEnrollment
        ) -> PeerAuthenticator {
            { tokenData in
                guard let ownAuditSession, let peer = AnchoredTeam.ofAuditToken(tokenData) else {
                    return .deny("audit-token-unreadable")
                }
                guard let role = ModuleEventTrust.moduleRole(
                    forBundleIdentifier: peer.bundleIdentifier,
                    hostBundleIdentifier: hostBundleIdentifier
                ) else {
                    return .deny("peer-bundle-id-mismatch")
                }
                let enrollment = await resolveEnrollment(role)
                let startTime = ModuleHostLink.Environment.processStartTime(peer.pid)
                switch ModuleEventTrust.evaluateHostPeer(
                    peer: peer,
                    peerStartTime: startTime,
                    ownSigning: ownSigning(),
                    ownBundleIdentifier: hostBundleIdentifier,
                    ownUID: ownUID,
                    ownAuditSession: ownAuditSession,
                    enrollment: { _ in enrollment }
                ) {
                case let .allow(allowedRole):
                    return .allow(AuthenticatedPeer(
                        role: allowedRole,
                        identity: peer,
                        startTime: startTime,
                        enrollmentGeneration: enrollment.enrollmentGeneration
                    ))
                case let .deny(reason):
                    return .deny(reason)
                }
            }
        }
    }
}
