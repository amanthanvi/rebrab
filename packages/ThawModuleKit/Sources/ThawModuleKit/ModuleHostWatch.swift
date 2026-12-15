//
//  ModuleHostWatch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import os

/// Ends a module when the Rebrab that launched it exits, however it exits. A Rebrab stopped by a signal
/// or a crash never gets to stop its modules, and they would keep their menu bar items, timers and
/// scripts with no host.
///
/// Rebrab passes its own process ID in `THAW_HOST_PID` (``ModuleHostAddress/hostProcessIdentifierKey``), the
/// same value a module uses to pick the copy it sends to. The parent can't be read from the process itself:
/// an app NSWorkspace opens is a child of launchd.
@MainActor
public final class ModuleHostWatch {
    /// What the launch environment says about the host.
    public enum HostProcess: Equatable, Sendable {
        /// No host named: the module was opened by hand and runs on its own.
        case absent
        /// The variable is there without a usable process ID.
        case malformed
        case identifier(pid_t)
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Rebrab module", category: "Host")

    private let source: DispatchSourceProcess
    private let onExit: @MainActor () -> Void
    private var hasFired = false

    /// The host the environment names.
    public nonisolated static func hostProcess(environment: [String: String] = ProcessInfo.processInfo.environment) -> HostProcess {
        guard let value = environment[ModuleHostAddress.hostProcessIdentifierKey] else { return .absent }
        guard let pid = pid_t(value), pid > 0 else { return .malformed }
        return .identifier(pid)
    }

    /// Watches the host the environment names and calls onExit when it ends, or at once when it already has.
    ///
    /// With no host named the module runs on its own, as one opened by hand does. A malformed value is
    /// logged and treated the same way: guessing a process to follow could end a module for another
    /// app's exit.
    /// - Parameter hostBundleIdentifier: when known, the process must still be that app, so a reused
    ///   process ID doesn't count as the host.
    public static func endWithHost(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hostBundleIdentifier: String?,
        isHost: (pid_t, String?) -> Bool = ModuleHostWatch.isHost,
        onExit: @escaping @MainActor () -> Void
    ) -> ModuleHostWatch? {
        switch hostProcess(environment: environment) {
        case .absent:
            return nil
        case .malformed:
            log.error("THAW_HOST_PID names no usable host process, so this module won't end with Rebrab")
            return nil
        case let .identifier(pid):
            guard isHost(pid, hostBundleIdentifier) else {
                if exists(pid) {
                    log.notice("Process \(pid, privacy: .public) is no longer Rebrab; its ID was reused, so quitting")
                } else {
                    log.notice("Rebrab process \(pid, privacy: .public) is already gone; quitting")
                }
                onExit()
                return nil
            }
            return ModuleHostWatch(pid: pid, onExit: onExit)
        }
    }

    /// Calls onExit once, on the main queue, when pid ends, and at once if it already has.
    public init(pid: pid_t, onExit: @escaping @MainActor () -> Void) {
        self.onExit = onExit
        source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                Self.log.notice("Rebrab process \(pid, privacy: .public) ended; quitting")
                self?.fire()
            }
        }
        source.resume()
        // libdispatch sends the exit event even for a process that ended before the source was set up; this
        // check doesn't wait for that event's turn on the main queue. fire() runs once either way.
        if !Self.exists(pid) {
            fire()
        }
    }

    /// Stops watching without calling onExit.
    public func cancel() {
        hasFired = true
        source.cancel()
    }

    private func fire() {
        guard !hasFired else { return }
        hasFired = true
        source.cancel()
        onExit()
    }

    /// Whether pid is a running process, and the app with bundleIdentifier when one is given.
    public nonisolated static func isHost(_ pid: pid_t, bundleIdentifier: String?) -> Bool {
        guard exists(pid) else { return false }
        guard let bundleIdentifier else { return true }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
        return app.bundleIdentifier == bundleIdentifier
    }

    nonisolated static func exists(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
