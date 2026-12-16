//
//  AgentsModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import NotchCoreUI
import SwiftUI

/// A local, one-way status display. No agent command, transcript, permission
/// decision or interaction with a terminal belongs in this module.
@MainActor
@Observable
public final class AgentsModule: NotchModule {
    public static let moduleID: ModuleID = "agents"
    public static let profileKeys = ["attention", "finished", "attentionDuration", "finishedDuration"]

    private let host: AgentsHost?
    private var context: NotchModuleContext?
    private var listener: AgentListener?
    private var generation = UUID()
    private var timer: Task<Void, Never>?
    private var lastBanner: ContinuousClock.Instant?
    private(set) var pendingAttention: ContinuousClock.Instant?
    private typealias Request = (notice: AgentSessions.Notice, row: AgentSession)
    private var active = false
    private var sessions = AgentSessions()
    private(set) var listenerFailed = false
    private(set) var signals: [Agent: Date] = [:]
    private(set) var banner: AgentSession?
    private(set) var notice: AgentSessions.Notice?
    var rows: [AgentSession] { sessions.rows }
    var primary: AgentSession? { rows.first(where: \.showsActivity) }

    public init(host: AgentsHost? = nil) {
        self.host = host
    }

    public func start(context: NotchModuleContext) throws {
        stop()
        self.context = context
        for agent in Agent.allCases {
            signals[agent] = context.defaults.object(forKey: agent.lastSignalKey) as? Date
        }
        context.log(.info, "started")
        guard let host, host.owner != nil else { return }
        guard let socket = host.socket else {
            listenerFailed = true
            return
        }
        let current = generation
        let listener = AgentListener(socket: socket) { [weak self] update in
            guard let self, self.generation == current else { return }
            switch update {
            case .failed:
                listenerFailed = true
                context.log(.error, "agent listener unavailable")
            case let .signals(batch):
                for signal in batch {
                    receive(signal)
                }
            case .listening:
                listenerFailed = false
            }
        }
        self.listener = listener
        listener.start()
    }

    public func stop() {
        generation = UUID()
        listener?.stop()
        listener = nil
        timer?.cancel()
        timer = nil
        if active { context?.end(key: "session") }
        endBanner()
        lastBanner = nil
        active = false
        sessions = AgentSessions()
        signals = [:]
        listenerFailed = false
        context = nil
    }

    func reset(_ agent: Agent) {
        sessions.clear(agent)
        signals[agent] = nil
        context?.defaults.removeObject(forKey: agent.lastSignalKey)
        refresh()
    }

    func receive(_ signal: AgentSignal, at now: ContinuousClock.Instant = .now) {
        guard let context, context.defaults.bool(forKey: signal.agent.installedKey),
              context.defaults.bool(forKey: signal.agent.enabledKey, default: true) else { return }
        signals[signal.agent] = context.now
        context.defaults.set(context.now, forKey: signal.agent.lastSignalKey)
        let next = sessions.receive(signal, at: now)
        if let next, let session = signal.session,
           let row = rows.first(where: { $0.id == signal.agent.rawValue + "-" + session })
        {
            refresh(at: now, request: (next, row))
        } else {
            refresh(at: now)
        }
    }

    /// A wake can service both a session timeout and a deferred banner.
    func advance(to now: ContinuousClock.Instant) {
        sessions.advance(to: now)
        refresh(at: now)
    }

    func disableBanner(_ kind: AgentSessions.Notice) {
        if kind == .attention { pendingAttention = nil }
        if notice == kind { endBanner() }
    }

    private func endBanner() {
        if banner != nil { context?.end(key: "banner") }
        banner = nil
        notice = nil
        pendingAttention = nil
    }

    private func updateBanner(_ request: Request?, at now: ContinuousClock.Instant, context: NotchModuleContext) {
        let defaults = context.defaults
        let waiting = rows.first {
            $0.phase.needsAttention && defaults.bool(forKey: $0.agent.installedKey)
                && defaults.bool(forKey: $0.agent.enabledKey, default: true)
        }
        let eligible = lastBanner.map { $0 + .seconds(5) } ?? now
        if let waiting, defaults.bool(forKey: "attention", default: true) {
            if request?.notice == .attention || pendingAttention != nil {
                if now >= eligible {
                    publish(.attention, for: waiting, at: now, context: context)
                    return
                }
                // Upgrade the existing overlay in place. Only a lower-priority activity or
                // an empty slot needs a publication when the five-second limit lifts.
                if notice != .attention { pendingAttention = eligible }
                if banner != nil { notice = .attention }
            }
            // If one request resolves, the combined notice follows whoever still needs input.
            if notice == .attention { banner = waiting }
            return
        }
        disableBanner(.attention)
        if let banner, !rows.contains(where: { $0.id == banner.id && $0.phase == banner.phase && $0.received == banner.received }) {
            endBanner()
        }
        if let request, request.notice == .finished, now >= eligible, defaults.bool(forKey: request.notice.key) {
            publish(.finished, for: request.row, at: now, context: context)
        }
    }

    private func publish(_ next: AgentSessions.Notice, for session: AgentSession, at now: ContinuousClock.Instant, context: NotchModuleContext) {
        let duration = NotchBannerDuration.valid(context.defaults.object(forKey: next.durationKey), fallback: 15, among: NotchBannerDuration.agentChoices)
        banner = session
        notice = next
        pendingAttention = nil
        lastBanner = now
        context.publish(Activity(
            id: context.activityID("banner"),
            priority: next == .attention ? 80 : 40,
            interruption: .active,
            lanes: [.overlay],
            createdAt: context.now,
            expiresAt: context.now.addingTimeInterval(duration)
        ))
    }

    private func refresh(at now: ContinuousClock.Instant = .now, request: Request? = nil) {
        guard let context else { return }
        if let primary {
            context.publish(Activity(
                id: context.activityID("session"),
                priority: primary.phase.priority * 10,
                interruption: primary.phase.needsAttention ? .active : .passive,
                lanes: [.trailing, .center, .leading],
                createdAt: context.now
            ))
            active = true
        } else if active {
            context.end(key: "session")
            active = false
        }
        updateBanner(request, at: now, context: context)
        timer?.cancel()
        guard let deadline = [sessions.nextDeadline, pendingAttention].compactMap(\.self).min() else { return }
        timer = Task { [weak self] in
            do {
                try await Task.sleep(until: deadline, tolerance: .seconds(1), clock: .continuous)
            } catch { return }
            guard !Task.isCancelled, let self else { return }
            advance(to: .now)
        }
    }

    public func compactView(for activity: ActivityID, lane: ActivityLane) -> AnyView? {
        guard activity.module == id, ["demo", "session"].contains(activity.key) else { return nil }
        return AnyView(AgentCompact(module: self, expanded: lane == .center))
    }

    public func previewView(for activity: ActivityID) -> AnyView? {
        guard activity.module == id, ["demo", "session"].contains(activity.key) else { return nil }
        return AnyView(AgentCompact(module: self, expanded: true))
    }

    public func bannerView(for activity: ActivityID) -> AnyView? {
        guard activity.module == id, activity.key == "banner", banner != nil else { return nil }
        return AnyView(AgentBanner(module: self))
    }

    public var trayPage: NotchTrayPage? {
        guard let context else { return nil }
        return NotchTrayPage(id: id, title: String(localized: "Agents"), systemImage: "sparkles") { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(AgentTray(module: self, defaults: context.defaults))
        }
    }

    public func settingsView() -> AnyView? {
        guard let context else { return nil }
        return AnyView(AgentSettings(host: host, defaults: context.defaults, module: self, marker: context.callMarker("AgentHooks")))
    }

    /// Removing the configuration remains possible when the listener is disabled.
    public static func inactiveSettings(host: AgentsHost, defaults: NotchDefaults) -> AnyView {
        AnyView(AgentSettings(host: host, defaults: defaults, module: nil, marker: .none))
    }
}

extension AgentSessions.Notice {
    var key: String { self == .attention ? "attention" : "finished" }
    var durationKey: String { key + "Duration" }
}

extension Agent {
    var enabledKey: String { rawValue + "Enabled" }
    var lastSignalKey: String { rawValue + "LastSignal" }
    var installedKey: String { rawValue + "Installed" }
    var bookmarkKey: String { rawValue + "Folder" }
}
