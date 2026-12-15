//
//  ModuleHostLink.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import os

/// Sends a module's requests to its own running Rebrab (``ModuleHostAddress``). Checking a host's
/// signature can read its whole bundle, so that happens on a serial queue, off the main thread, with
/// requests sent in the order they were asked for.
public final class ModuleHostLink: @unchecked Sendable {
    /// What the link reads from and does to the system.
    public struct Environment: Sendable {
        public var running: @Sendable (String) -> [ModuleHostAddress.RunningApp]
        public var startTime: @Sendable (Int32) -> UInt64?
        public var check: @Sendable (ModuleHostAddress.RunningApp) -> AnchoredTeam.Check
        public var ownSigning: @Sendable () -> AnchoredTeam.OwnSigning
        public var open: @Sendable (URL, URL) -> Void

        public init(
            running: @escaping @Sendable (String) -> [ModuleHostAddress.RunningApp],
            startTime: @escaping @Sendable (Int32) -> UInt64?,
            check: @escaping @Sendable (ModuleHostAddress.RunningApp) -> AnchoredTeam.Check,
            ownSigning: @escaping @Sendable () -> AnchoredTeam.OwnSigning,
            open: @escaping @Sendable (URL, URL) -> Void
        ) {
            self.running = running
            self.startTime = startTime
            self.check = check
            self.ownSigning = ownSigning
            self.open = open
        }
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Rebrab module", category: "Host")

    private let hostBundleIdentifier: String?
    private let hostProcessIdentifier: Int32?
    private let moduleBundleURL: URL?
    private let environment: Environment
    private let queue = DispatchQueue(label: "Rebrab module host link")

    // Touched only on queue.
    private var trust = HostTrust()
    private var own: AnchoredTeam.OwnSigning?

    public init(
        hostBundleIdentifier: String?,
        hostProcessIdentifier: Int32? = ModuleHostAddress.hostProcessIdentifier(),
        moduleBundleURL: URL? = Bundle.main.bundleURL,
        environment: Environment = .live
    ) {
        self.hostBundleIdentifier = hostBundleIdentifier
        self.hostProcessIdentifier = hostProcessIdentifier
        self.moduleBundleURL = moduleBundleURL
        self.environment = environment
    }

    /// Sends url to the host once it checks out, after any request asked for earlier. With no host to trust,
    /// the request is logged and dropped. It is sent to the host's bundle location, so if that copy quits
    /// between the check and the send, LaunchServices can start that same copy again.
    public func send(_ url: URL) {
        queue.async { [self] in
            guard let host = resolveHost() else {
                Self.log.error("No running Rebrab to send \(url.host ?? "", privacy: .public) to")
                return
            }
            environment.open(url, host)
        }
    }

    /// Whether a host this module may send to is running. It waits for requests already asked for.
    public func isHostRunning() -> Bool {
        queue.sync { resolveHost() != nil }
    }

    /// Waits until every request asked for so far has been handed to the system, as a module quits.
    public func waitForPendingSends() {
        queue.sync {}
    }

    private func resolveHost() -> URL? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let hostBundleIdentifier else { return nil }
        let own = own ?? readOwnSigning()
        return ModuleHostAddress.hostApplicationURL(
            hostBundleIdentifier: hostBundleIdentifier,
            hostProcessIdentifier: hostProcessIdentifier,
            moduleBundleURL: moduleBundleURL,
            own: own,
            running: environment.running(hostBundleIdentifier),
            hostTeam: { app in
                let team = trust.team(of: app, startTime: environment.startTime(app.processIdentifier), check: environment.check) { reason in
                    Self.log.error("Refused Rebrab process \(app.processIdentifier, privacy: .public): \(reason, privacy: .public)")
                }
                if case let .team(ownTeam) = own, let team, team != ownTeam {
                    Self.log.error("Refused Rebrab process \(app.processIdentifier, privacy: .public): signed by team \(team, privacy: .public), not this module's")
                }
                return team
            }
        )
    }

    /// The module's own signature. One that checks out is read once; one that doesn't is read again at the
    /// next send.
    private func readOwnSigning() -> AnchoredTeam.OwnSigning {
        let signing = environment.ownSigning()
        if signing == .unverified {
            Self.log.error("This module's own signature doesn't check out, so it trusts no Rebrab")
        } else {
            own = signing
        }
        return signing
    }
}

public extension ModuleHostLink.Environment {
    /// The running system: NSRunningApplication, each process's signature and NSWorkspace.
    static let live = Self(
        running: { bundleIdentifier in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).filter { !$0.isTerminated }.map {
                ModuleHostAddress.RunningApp(processIdentifier: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier, bundleURL: $0.bundleURL)
            }
        },
        startTime: processStartTime(_:),
        check: { app in AnchoredTeam.ofProcess(app.processIdentifier, bundleURL: app.bundleURL, bundleIdentifier: app.bundleIdentifier) },
        ownSigning: { AnchoredTeam.ofThisProcess() },
        open: { url, host in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.open([url], withApplicationAt: host, configuration: configuration) { _, error in
                if let error {
                    Logger(subsystem: Bundle.main.bundleIdentifier ?? "Rebrab module", category: "Host")
                        .error("Could not send \(url.host ?? "", privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
        }
    )

    /// When pid started, in microseconds since 1970, or nil when it isn't running.
    static func processStartTime(_ pid: Int32) -> UInt64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return UInt64(start.tv_sec) * 1_000_000 + UInt64(start.tv_usec)
    }
}
