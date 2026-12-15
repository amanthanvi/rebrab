//
//  OwnerHealth.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel

/// Which apps with menu bar items have stopped responding long enough to offer a force quit (MB-SEC-028), and when
/// MenuBarAgent itself has, for the automatic refresh (MB-SEC-063). Pure: OwnerHealthMonitor feeds it and acts.
///
/// An app counts once it has missed the walk's deadline and not answered on time since (SlowResponderLedger) for
/// `offerAfter`, and the window server also says it isn't responding. Each process is offered once: a "Not Now"
/// stands until the app quits. MenuBarAgent counts once the window server has said it isn't responding at every look
/// for `agentRestartAfter`; it's restarted at most once per process.
nonisolated struct OwnerHealth: Equatable {
    static let offerAfter: Duration = .seconds(20)
    static let agentRestartAfter: Duration = .seconds(15)

    /// Processes already offered.
    private(set) var offered: Set<pid_t> = []
    /// MenuBarAgent's process and when it was first seen not responding, at the looks since.
    private var agentUnresponsive: (pid: pid_t, since: ContinuousClock.Instant)?
    /// MenuBarAgent processes already restarted.
    private(set) var restartedAgents: Set<pid_t> = []

    static func == (lhs: OwnerHealth, rhs: OwnerHealth) -> Bool {
        lhs.offered == rhs.offered && lhs.restartedAgents == rhs.restartedAgents && lhs.agentUnresponsive?.pid == rhs.agentUnresponsive?.pid
    }

    /// The apps to offer a force quit for now, oldest first. `running` drops what was offered for processes gone.
    mutating func ownersToOffer(
        unansweredSince: [pid_t: ContinuousClock.Instant],
        isUnresponsive: (pid_t) -> Bool,
        running: Set<pid_t>,
        now: ContinuousClock.Instant
    ) -> [pid_t] {
        offered.formIntersection(running)
        let due = unansweredSince
            .filter { running.contains($0.key) && !offered.contains($0.key) && now - $0.value >= Self.offerAfter }
            .sorted { $0.value < $1.value }
            .map(\.key)
            .filter(isUnresponsive)
        offered.formUnion(due)
        return due
    }

    /// Whether to restart MenuBarAgent now: the setting is on, and the same process hasn't responded at any look for
    /// `agentRestartAfter`. A look that finds it responding, or a new process, starts the count again.
    mutating func shouldRestartAgent(pid: pid_t?, isUnresponsive: Bool, enabled: Bool, now: ContinuousClock.Instant) -> Bool {
        guard enabled, let pid, isUnresponsive else {
            agentUnresponsive = nil
            return false
        }
        if agentUnresponsive?.pid != pid { agentUnresponsive = (pid, now) }
        guard !restartedAgents.contains(pid), let since = agentUnresponsive?.since, now - since >= Self.agentRestartAfter else {
            return false
        }
        restartedAgents.insert(pid)
        return true
    }
}

/// Looks at item owners' health every 15 s while idle work may run, offers to force quit an app that stopped
/// responding (the user confirms each time), and restarts MenuBarAgent when it stops responding, if that's turned on.
@MainActor
final class OwnerHealthMonitor {
    /// Defaults key for the automatic menu bar refresh (off unless chosen, in Settings › Tools › Repair).
    nonisolated static let restartsUnresponsiveMenuBarKey = "RebrabRestartsUnresponsiveMenuBar"

    struct Environment {
        var unansweredSince: @MainActor () -> [pid_t: ContinuousClock.Instant] = {
            MenuBarItemAXProvider.slowResponders.withLock { $0.unansweredSince() }
        }

        var isUnresponsive: @MainActor (pid_t) -> Bool = { Bridging.isProcessUnresponsive($0) }
        var runningApps: @MainActor () -> [pid_t: String] = {
            Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.localizedName ?? $0.bundleIdentifier ?? "\($0.processIdentifier)") }, uniquingKeysWith: { first, _ in first })
        }

        var agentPID: @MainActor () -> pid_t? = {
            NSRunningApplication.runningApplications(withBundleIdentifier: SharedConstants.menuBarHostingBundleID).first?.processIdentifier
        }

        var restartsMenuBar: @MainActor () -> Bool = { Defaults.store.bool(forKey: OwnerHealthMonitor.restartsUnresponsiveMenuBarKey) }
        /// Rebrab is stood down: another manager runs, or a restore is under way. Nothing is offered or restarted.
        var isStoodDown: @MainActor () -> Bool = { MenuBarMechanism.shared.standDownReason != nil }
        /// Asks whether to force quit the app; true to quit it.
        var confirmForceQuit: @MainActor (_ name: String) -> Bool = OwnerHealthMonitor.askToForceQuit
        var forceQuit: @MainActor (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.forceTerminate() }
        var restartMenuBar: @MainActor () async -> Void = {
            do { try await MaintenanceTools.restartMenuBar() } catch { DiagLog(category: "OwnerHealth").error("Restarting the menu bar failed: \(error)") }
        }

        var now: @MainActor () -> ContinuousClock.Instant = { .now }
        var schedule: @MainActor (_ tick: @escaping @MainActor () async -> Void) -> AnyCancellable = { tick in
            IdleGate.shared.repeating(every: 15, tolerance: 3) { await tick() }
        }
    }

    /// The app's own, started with the live menu bar session.
    static let shared = OwnerHealthMonitor()

    private let diagLog = DiagLog(category: "OwnerHealth")
    private let environment: Environment
    private(set) var health = OwnerHealth()
    private var ticks: AnyCancellable?
    private var isLooking = false

    init(environment: Environment = Environment()) {
        self.environment = environment
    }

    var isRunning: Bool {
        ticks != nil
    }

    func start() {
        guard ticks == nil else { return }
        ticks = environment.schedule { [weak self] in await self?.look() }
    }

    func stop() {
        ticks?.cancel()
        ticks = nil
    }

    /// One look: offers each app that stopped responding, then restarts MenuBarAgent if it did and that's turned on.
    func look() async {
        // Stopped (Restore and Quit, quit) or stood down: a tick already under way does nothing.
        guard !isLooking, isRunning, !environment.isStoodDown() else { return }
        isLooking = true
        defer { isLooking = false }
        offerStuckOwners()
        guard isRunning, !environment.isStoodDown() else { return }
        let enabled = environment.restartsMenuBar()
        let agent = enabled ? environment.agentPID() : nil
        let agentStuck = agent.map { environment.isUnresponsive($0) } ?? false
        if health.shouldRestartAgent(pid: agent, isUnresponsive: agentStuck, enabled: enabled, now: environment.now()) {
            diagLog.warning("MenuBarAgent isn't responding; restarting the menu bar")
            await environment.restartMenuBar()
        }
    }

    private func offerStuckOwners() {
        let unanswered = environment.unansweredSince()
        // Once an offer was declined we still need to notice when that process quits.
        guard !unanswered.isEmpty || !health.offered.isEmpty else { return }
        let apps = environment.runningApps()
        let due = health.ownersToOffer(
            unansweredSince: unanswered,
            isUnresponsive: { environment.isUnresponsive($0) },
            running: Set(apps.keys),
            now: environment.now()
        )
        for pid in due {
            // The question is modal: a stop or stand-down while one was up ends the rest.
            guard isRunning, !environment.isStoodDown() else { return }
            let name = apps[pid] ?? "\(pid)"
            diagLog.warning("\(name) isn't responding; offering to force quit it")
            // Asked again right before quitting: an app that answered meanwhile isn't quit.
            if environment.confirmForceQuit(name), environment.isUnresponsive(pid) {
                diagLog.warning("Force quitting \(name) at the user's request")
                environment.forceQuit(pid)
            }
        }
    }

    /// The question, one app at a time. Force Quit is never the default button.
    static func askToForceQuit(_ name: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "“\(name)” isn’t responding")
        alert.informativeText = String(localized: "Its menu bar items can’t be read or moved while it’s stuck. Force quitting it loses any unsaved changes in it.")
        alert.addButton(withTitle: String(localized: "Not Now"))
        alert.addButton(withTitle: String(localized: "Force Quit"))
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }
}
