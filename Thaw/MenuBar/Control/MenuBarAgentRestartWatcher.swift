//
//  MenuBarAgentRestartWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Tells the session when MenuBarAgent comes back as a new process: launchd restarting it after a crash, or
/// Tools › Restart Menu Bar… quitting it. The Standard hider's assessment assertion lives with the agent that
/// accepted it, so a new agent starts with every app shown until the assertion is installed again.
///
/// Read through key-value observation of the running applications, which sees the agent (an LSUIElement
/// process) where launch notifications don't. The gap while launchd relaunches it, with no agent at all, is
/// not a restart; the new process is.
@MainActor
final class MenuBarAgentRestartWatcher {
    private var observer: RunningApplicationsObserver?
    private let agentPIDs: @MainActor () -> Set<pid_t>
    private let onRestart: @MainActor () -> Void
    private var detector = AgentProcessDetector()

    /// - Parameters:
    ///   - agentPIDs: MenuBarAgent's processes now; tests answer in its place.
    ///   - onRestart: Called once for each new agent process seen after the first.
    init(
        agentPIDs: @escaping @MainActor () -> Set<pid_t> = MenuBarAgentRestartWatcher.liveAgentPIDs,
        onRestart: @escaping @MainActor () -> Void
    ) {
        self.agentPIDs = agentPIDs
        self.onRestart = onRestart
    }

    var isWatching: Bool {
        observer?.isObserving == true
    }

    /// Reads the agent's process now, as the one to tell restarts from, and starts watching.
    func start() {
        guard observer == nil else { return }
        _ = detector.observe(agentPIDs())
        let observer = RunningApplicationsObserver { [weak self] in self?.noteRunningApplicationsChanged() }
        observer.start()
        self.observer = observer
        // A restart between the first read and the observer's start would otherwise go unseen.
        noteRunningApplicationsChanged()
    }

    func stop() {
        observer?.stop()
        observer = nil
    }

    /// Reads the agent's processes again and calls back when they mean it restarted.
    func noteRunningApplicationsChanged() {
        if detector.observe(agentPIDs()) { onRestart() }
    }

    static func liveAgentPIDs() -> Set<pid_t> {
        Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: SharedConstants.menuBarHostingBundleID)
                .filter { !$0.isTerminated }
                .map(\.processIdentifier)
        )
    }
}

/// Tells a restarted MenuBarAgent apart from the one already seen: a restart is a PID that wasn't there at the last
/// read. Overlapping processes ({100} → {100, 101} → {101}) count once, the gap while launchd relaunches it counts
/// for nothing, and the first agent after a start with none counts as a restart.
nonisolated struct AgentProcessDetector: Equatable {
    /// The agent's processes at the last read that found any; nil before the first read.
    private var known: Set<pid_t>?

    mutating func observe(_ pids: Set<pid_t>) -> Bool {
        guard let known else {
            self.known = pids
            return false
        }
        let fresh = pids.subtracting(known)
        if !pids.isEmpty { self.known = pids }
        return !fresh.isEmpty
    }
}
