//
//  AgentSessions.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation

enum AgentPhase: Equatable {
    case ready, working, permission, input, unconfirmed, background(Int), done, interrupted, failed, quiet

    var needsAttention: Bool {
        self == .permission || self == .input
    }

    var priority: Int {
        switch self {
        case .permission, .input: 3
        case .working, .unconfirmed, .background: 2
        case .done, .interrupted, .failed: 1
        case .ready, .quiet: 0
        }
    }
}

struct AgentSession: Identifiable {
    let id: String
    let agent: Agent
    let number: Int
    var received: ContinuousClock.Instant
    var phase = AgentPhase.ready
    var showsActivity = false
    private var turns: [String] = []

    init(id: String, agent: Agent, number: Int, received: ContinuousClock.Instant) {
        self.id = id
        self.agent = agent
        self.number = number
        self.received = received
    }

    var deadline: ContinuousClock.Instant {
        let seconds = switch phase {
        case .permission, .input: 120
        case .working, .background, .unconfirmed: 900
        case .done, .failed, .interrupted: showsActivity ? 120 : (agent == .codex ? 600 : 1800)
        case .ready, .quiet: 7200
        }
        return received + .seconds(seconds)
    }

    mutating func advance(to now: ContinuousClock.Instant) -> Bool {
        if now >= received + .seconds(7200) { return false }
        if phase.needsAttention, now >= deadline { phase = .unconfirmed }
        if phase.priority == 2, now >= deadline { phase = .quiet }
        if phase.priority == 1 {
            if now >= received + .seconds(agent == .codex ? 600 : 1800) { return false }
            if now >= deadline { showsActivity = false }
        }
        if phase == .quiet { showsActivity = false }
        return true
    }

    mutating func apply(_ signal: AgentSignal, at now: ContinuousClock.Instant) -> AgentSessions.Notice? {
        guard signal.event != .start || !signal.compact else { return nil }
        let previous = phase
        let terminal = [.stop, .interrupt, .failure].contains(signal.event)
        if signal.event == .start {
            turns.removeAll()
        } else if let turn = signal.turn, turn != turns.last {
            guard !turns.contains(turn) else { return nil }
            if terminal, previous.priority >= 2, !turns.isEmpty { return nil }
            turns.append(turn)
            if turns.count > 16 { turns.removeFirst() }
        } else if previous.priority == 1, !(signal.event == .permission && signal.turn == nil) {
            return nil
        }
        phase = Self.phase(for: signal)
        received = now
        showsActivity = phase.priority > 0
        if phase.needsAttention, !previous.needsAttention { return .attention }
        if terminal { return .finished }
        return nil
    }

    private static func phase(for signal: AgentSignal) -> AgentPhase {
        switch signal.event {
        case .start, .end: .ready
        case .submit, .request: .working
        case .notification, .permission: signal.permission ? .permission : .input
        case .stop: signal.background > 0 ? .background(signal.background) : .done
        case .interrupt: .interrupted
        case .failure: .failed
        }
    }
}

/// Bounded, in-memory state. Only monotonic times from the receiving app drive
/// expiry. A delayed login shell must not finish a more recent Codex turn.
struct AgentSessions {
    enum Notice {
        case attention, finished
    }

    private var sessions: [String: AgentSession] = [:]
    private var ended: [String: ContinuousClock.Instant] = [:]
    private var number = 0

    var rows: [AgentSession] {
        sessions.values.sorted {
            ($0.phase.priority, $0.received, $0.number) > ($1.phase.priority, $1.received, $1.number)
        }
    }

    var nextDeadline: ContinuousClock.Instant? {
        (sessions.values.map(\.deadline) + ended.values).min()
    }

    mutating func advance(to now: ContinuousClock.Instant) {
        ended = ended.filter { $0.value > now }
        for key in sessions.keys where sessions[key]?.advance(to: now) == false {
            sessions[key] = nil
        }
    }

    mutating func clear(_ agent: Agent) {
        sessions = sessions.filter { $0.value.agent != agent }
        ended = ended.filter { !$0.key.hasPrefix(agent.rawValue + "-") }
    }

    @discardableResult
    mutating func receive(_ signal: AgentSignal, at now: ContinuousClock.Instant) -> Notice? {
        advance(to: now)
        guard let session = signal.session else { return nil }
        let key = signal.agent.rawValue + "-" + session
        if signal.event == .start { ended[key] = nil }
        guard ended[key] == nil else { return nil }
        if signal.event == .end {
            sessions[key] = nil
            ended[key] = now + .seconds(60)
            if ended.count > 32, let first = ended.min(by: { $0.value < $1.value }) { ended[first.key] = nil }
            return nil
        }
        if sessions[key] == nil {
            if sessions.count == 32, let first = sessions.values.min(by: { $0.received < $1.received }) {
                sessions[first.id] = nil
            }
            number += 1
            sessions[key] = AgentSession(id: key, agent: signal.agent, number: number, received: now)
        }
        return sessions[key]?.apply(signal, at: now)
    }
}
