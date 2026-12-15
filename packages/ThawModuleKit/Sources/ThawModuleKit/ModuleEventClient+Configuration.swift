//
//  ModuleEventClient+Configuration.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Darwin
import Foundation

public extension ModuleEventClient {
    typealias HostAuthenticator = @Sendable (Data) -> ModuleEventTrust.ClientDecision

    struct Configuration: Sendable {
        public var role: ModuleIdentifier
        public var hostBundleIdentifier: String
        public var hostProcessIdentifier: pid_t?
        public var socketPathHint: String?
        public var moduleBundleURL: URL?
        public var applicationSupport: URL
        public var temporaryDirectory: URL?
        public var backoffDelays: [TimeInterval]
        /// How long an open connection with no host frame yet must stay alive before resetting backoff.
        public var acceptConfirmationSeconds: TimeInterval
        public var watchRunningApps: Bool
        public var runningHosts: @Sendable () -> [ModuleHostAddress.RunningApp]
        public var isPIDAlive: @Sendable (pid_t) -> Bool
        public var authenticator: HostAuthenticator

        public init(
            role: ModuleIdentifier,
            hostBundleIdentifier: String,
            hostProcessIdentifier: pid_t? = ModuleHostAddress.hostProcessIdentifier(),
            socketPathHint: String? = ModuleLaunchEnvironment.hostSocketPath(),
            moduleBundleURL: URL? = Bundle.main.bundleURL,
            applicationSupport: URL = .applicationSupportDirectory,
            temporaryDirectory: URL? = ModuleEventSocketPath.darwinUserTempDirectory(),
            backoffDelays: [TimeInterval] = [0.5, 1, 2, 4, 8],
            acceptConfirmationSeconds: TimeInterval = 5.5,
            watchRunningApps: Bool = true,
            runningHosts: (@Sendable () -> [ModuleHostAddress.RunningApp])? = nil,
            isPIDAlive: @escaping @Sendable (pid_t) -> Bool = { pid in kill(pid, 0) == 0 || errno == EPERM },
            authenticator: HostAuthenticator? = nil
        ) {
            self.role = role
            self.hostBundleIdentifier = hostBundleIdentifier
            self.hostProcessIdentifier = hostProcessIdentifier
            self.socketPathHint = socketPathHint
            self.moduleBundleURL = moduleBundleURL
            self.applicationSupport = applicationSupport
            self.temporaryDirectory = temporaryDirectory
            self.backoffDelays = backoffDelays.isEmpty ? [0.5] : backoffDelays
            self.acceptConfirmationSeconds = max(acceptConfirmationSeconds, 0.05)
            self.watchRunningApps = watchRunningApps
            self.runningHosts = runningHosts ?? {
                NSRunningApplication.runningApplications(withBundleIdentifier: hostBundleIdentifier)
                    .filter { !$0.isTerminated }
                    .map {
                        ModuleHostAddress.RunningApp(
                            processIdentifier: $0.processIdentifier,
                            bundleIdentifier: $0.bundleIdentifier,
                            bundleURL: $0.bundleURL
                        )
                    }
            }
            self.isPIDAlive = isPIDAlive
            self.authenticator = authenticator ?? Self.liveAuthenticator(
                hostBundleIdentifier: hostBundleIdentifier,
                expectedHostPID: hostProcessIdentifier,
                moduleBundleURL: moduleBundleURL
            )
        }

        public static func liveAuthenticator(
            hostBundleIdentifier: String,
            expectedHostPID: pid_t?,
            moduleBundleURL: URL?,
            ownSigning: @escaping @Sendable () -> AnchoredTeam.OwnSigning = { AnchoredTeam.ofThisProcess() },
            ownUID: uid_t = getuid(),
            ownAuditSession: au_asid_t? = AnchoredTeam.ownAuditSessionID()
        ) -> HostAuthenticator {
            { tokenData in
                guard let ownAuditSession, let peer = AnchoredTeam.ofAuditToken(tokenData) else {
                    return .deny("host-audit-token-unreadable")
                }
                let startTime = ModuleHostLink.Environment.processStartTime(peer.pid)
                return ModuleEventTrust.evaluateClientHost(
                    peer: peer,
                    peerStartTime: startTime,
                    hostBundleIdentifier: hostBundleIdentifier,
                    expectedHostPID: expectedHostPID,
                    moduleBundleURL: moduleBundleURL,
                    ownSigning: ownSigning(),
                    ownUID: ownUID,
                    ownAuditSession: ownAuditSession
                )
            }
        }
    }

    /// Resolves candidate socket paths across all matching running host PIDs (skipping none, so a `--settings`
    /// child with no socket never masks the main app's socket).
    static func candidateSocketPaths(
        hostBundleIdentifier: String,
        hostProcessIdentifier: pid_t?,
        socketPathHint: String?,
        moduleBundleURL: URL?,
        applicationSupport: URL,
        temporaryDirectory: URL?,
        runningHosts: [ModuleHostAddress.RunningApp],
        isPIDAlive: (pid_t) -> Bool
    ) -> (paths: [String], hasLiveCandidateHost: Bool) {
        if let fixedPID = hostProcessIdentifier {
            guard fixedPID > 0, isPIDAlive(fixedPID) else { return ([], false) }
            var paths: [String] = []
            if let hint = socketPathHint, ModuleEventSocketPath.isValidSunPath(hint) {
                paths.append(hint)
            }
            appendResolvedPaths(
                into: &paths,
                hostBundleIdentifier: hostBundleIdentifier,
                hostPID: fixedPID,
                applicationSupport: applicationSupport,
                temporaryDirectory: temporaryDirectory
            )
            return (paths, true)
        }
        let enclosing = moduleBundleURL.flatMap(ModuleHostAddress.enclosingAppURL(ofModuleAt:))
        let candidates = runningHosts.filter { app in
            guard app.bundleIdentifier == hostBundleIdentifier, app.processIdentifier > 0 else { return false }
            if let enclosing {
                guard let url = app.bundleURL, ModuleHostAddress.samePlace(url, enclosing) else { return false }
            }
            return true
        }.sorted { $0.processIdentifier < $1.processIdentifier }
        guard !candidates.isEmpty else { return ([], false) }
        var paths: [String] = []
        for candidate in candidates {
            appendResolvedPaths(
                into: &paths,
                hostBundleIdentifier: hostBundleIdentifier,
                hostPID: candidate.processIdentifier,
                applicationSupport: applicationSupport,
                temporaryDirectory: temporaryDirectory
            )
        }
        return (paths, true)
    }

    private static func appendResolvedPaths(
        into paths: inout [String],
        hostBundleIdentifier: String,
        hostPID: pid_t,
        applicationSupport: URL,
        temporaryDirectory: URL?
    ) {
        if let resolved = ModuleEventSocketPath.resolve(
            hostBundleIdentifier: hostBundleIdentifier,
            hostPID: hostPID,
            applicationSupport: applicationSupport,
            temporaryDirectory: temporaryDirectory
        )?.socketPath, !paths.contains(resolved) {
            paths.append(resolved)
        }
        let socketName = ModuleEventSocketPath.socketFileName(for: hostPID)
        if let fallback = ModuleEventSocketPath.resolveFallback(
            hostBundleIdentifier: hostBundleIdentifier,
            socketName: socketName,
            temporaryDirectory: temporaryDirectory
        )?.socketPath, !paths.contains(fallback) {
            paths.append(fallback)
        }
    }
}
