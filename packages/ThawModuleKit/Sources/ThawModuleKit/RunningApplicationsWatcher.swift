//
//  RunningApplicationsWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Tells which processes started and which quit, for every app, menu bar apps included.
///
/// NSWorkspace's launch and quit notifications aren't posted for apps with `LSUIElement`, which most menu bar apps,
/// Rebrab and its modules are, nor for background apps. The running list is: this observes it and compares each new
/// list with the last one it saw (#210).
///
/// Lifecycle: the observation lives from ``start()`` until ``stop()`` or until the watcher is released, which
/// invalidates it. A change can arrive on any thread; it is handed to the main actor before the list is read.
@MainActor
public final class RunningApplicationsWatcher {
    /// One running process: its ID and, when it has one, its bundle ID.
    public struct Process: Hashable, Sendable {
        public let pid: pid_t
        public let bundleIdentifier: String?

        public init(pid: pid_t, bundleIdentifier: String?) {
            self.pid = pid
            self.bundleIdentifier = bundleIdentifier
        }
    }

    private let read: @MainActor () -> Set<Process>
    private let onChange: @MainActor (_ launched: [Process], _ quit: [Process]) -> Void
    private var known: Set<Process> = []
    private var observation: NSKeyValueObservation?

    /// - Parameters:
    ///   - read: The processes running now; the system's list unless a test supplies one.
    ///   - onChange: Called with the processes that started and those that quit since the last list, each in process
    ///     ID order, only when either is non-empty.
    public init(
        read: @escaping @MainActor () -> Set<Process> = { RunningApplicationsWatcher.running() },
        onChange: @escaping @MainActor (_ launched: [Process], _ quit: [Process]) -> Void
    ) {
        self.read = read
        self.onChange = onChange
    }

    public var isWatching: Bool {
        observation != nil
    }

    /// Takes the current list as the starting point and watches for changes. Calling it again does nothing.
    public func start() {
        guard observation == nil else { return }
        known = read()
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    public func stop() {
        observation?.invalidate()
        observation = nil
    }

    /// Reads the list again and reports what changed since the last read.
    public func refresh() {
        let current = read()
        let (launched, quit) = Self.changes(from: known, to: current)
        known = current
        guard !launched.isEmpty || !quit.isEmpty else { return }
        onChange(launched, quit)
    }

    /// The processes in `new` but not `old` (started) and in `old` but not `new` (quit), each in process ID order.
    public nonisolated static func changes(from old: Set<Process>, to new: Set<Process>) -> (launched: [Process], quit: [Process]) {
        (new.subtracting(old).sorted { $0.pid < $1.pid }, old.subtracting(new).sorted { $0.pid < $1.pid })
    }

    /// Every running process NSWorkspace lists that hasn't terminated.
    public static func running() -> Set<Process> {
        Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map {
            Process(pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier)
        })
    }
}
