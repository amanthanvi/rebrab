//
//  RunningAppsReader.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Reads which apps are running, by bundle ID, without asking again about each one it already knows.
///
/// After each turn of the run loop, the first property read from an `NSRunningApplication` is a round trip to
/// LaunchServices, so asking all of them on every app switch takes milliseconds. This keeps each app's bundle ID, which
/// never changes, and asks the kernel, which is far cheaper, whether its process is still the same one. When the kernel
/// can't confirm that, LaunchServices is asked as if the app were new: its process ended, its process ID was reused, or
/// it belongs to another user.
///
/// It only saves anything while something in this process observes `NSWorkspace.runningApplications`. Until then
/// NSWorkspace makes new objects on every turn of the run loop, and a new object is always asked.
@MainActor
final class RunningAppsReader {
    private struct Known {
        /// Held so that its address, the key it is known by, isn't given to another object.
        let app: NSRunningApplication
        let bundleIdentifier: String
        let pid: pid_t
        let started: UInt64
    }

    private var known: [ObjectIdentifier: Known] = [:]
    private let list: @MainActor () -> [NSRunningApplication]
    private let startTime: (pid_t) -> UInt64?

    /// - Parameters:
    ///   - list: The running list; NSWorkspace's unless a test supplies one.
    ///   - startTime: When a running process started, or nil when it has ended or can't be looked up.
    init(
        list: @escaping @MainActor () -> [NSRunningApplication] = { NSWorkspace.shared.runningApplications },
        startTime: @escaping (pid_t) -> UInt64? = RunningAppsReader.kernelStartTime
    ) {
        self.list = list
        self.startTime = startTime
    }

    /// The bundle IDs of every listed app that hasn't terminated. An app that is no longer listed is forgotten.
    func bundleIdentifiers() -> Set<String> {
        var current: [ObjectIdentifier: Known] = [:]
        var running: Set<String> = []
        for app in list() {
            let id = ObjectIdentifier(app)
            if let seen = known[id], startTime(seen.pid) == seen.started {
                current[id] = seen
                running.insert(seen.bundleIdentifier)
                continue
            }
            // A process without a bundle ID is asked every time: it gets one if it execs into an app, however old it is.
            guard let bundleIdentifier = app.bundleIdentifier, !app.isTerminated else { continue }
            running.insert(bundleIdentifier)
            let pid = app.processIdentifier
            if let started = startTime(pid) {
                current[id] = Known(app: app, bundleIdentifier: bundleIdentifier, pid: pid, started: started)
            }
        }
        known = current
        return running
    }

    /// Lets go of every app, for when no trigger needs them.
    func forget() {
        known = [:]
    }

    /// When a process started, in microseconds since 1970. Nil for one that has ended, one that ended and wasn't yet reaped
    /// by its parent (`kill(pid, 0)` still finds that one), and one the kernel won't describe to this user.
    nonisolated static func kernelStartTime(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }
}
