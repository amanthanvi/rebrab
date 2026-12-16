//
//  AgentViews.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import NotchCoreUI
import SwiftUI

extension Agent {
    var name: String {
        self == .codex ? String(localized: "Codex") : String(localized: "Claude Code")
    }

    var symbol: String { self == .codex ? "terminal" : "chevron.left.forwardslash.chevron.right" }

    var waiting: String {
        switch self {
        case .codex: String(localized: "Waiting for Codex. Review the hooks in /hooks and finish a turn.")
        case .claude: String(localized: "Waiting for Claude Code. Start a session in a trusted folder.")
        }
    }
}

extension AgentPhase {
    var title: String {
        switch self {
        case .ready: String(localized: "Ready")
        case .working: String(localized: "Working")
        case .permission: String(localized: "Needs permission")
        case .input: String(localized: "Needs an answer")
        case .unconfirmed: String(localized: "May still need you")
        case let .background(count): String(localized: "Working in the background (\(count))")
        case .done: String(localized: "Done")
        case .interrupted: String(localized: "Interrupted")
        case .failed: String(localized: "Stopped with an error")
        case .quiet: String(localized: "No recent activity")
        }
    }

    var symbol: String {
        switch self {
        case .ready, .quiet: "circle"
        case .working, .background: "ellipsis.circle.fill"
        case .permission, .input: "hand.raised.fill"
        case .unconfirmed: "questionmark.circle"
        case .done: "checkmark.circle.fill"
        case .interrupted: "pause.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .permission, .input, .unconfirmed, .failed: .orange
        case .done: .green
        case .working, .background: .cyan
        default: .secondary
        }
    }
}

struct AgentCompact: View {
    let module: AgentsModule
    let expanded: Bool

    var body: some View {
        let rows = module.rows
        if let row = rows.first(where: \.showsActivity) {
            ViewThatFits {
                if expanded {
                    summary(row, count: rows.count, title: true)
                }
                summary(row, count: rows.count, title: false)
                // In a narrow ear, the phase matters more than the agent or session count.
                Image(systemName: row.phase.symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 14, maxHeight: 14)
                    .foregroundStyle(row.phase.color)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel("\(row.agent.name), \(row.phase.title), \(rows.count) sessions")
        } else {
            Image(systemName: "sparkles").accessibilityLabel("Agents")
        }
    }

    private func summary(_ row: AgentSession, count: Int, title: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: row.agent.symbol)
            Image(systemName: row.phase.symbol).foregroundStyle(row.phase.color)
            if title { Text(row.phase.title) }
            if count > 1 { Text(verbatim: String(count)).monospacedDigit() }
        }
        .font(title ? .body : .caption)
        .lineLimit(1)
        .fixedSize()
    }
}

struct AgentBanner: View {
    let module: AgentsModule

    var body: some View {
        if let row = module.banner {
            let waiting = module.rows.filter(\.phase.needsAttention).count
            HStack(spacing: 10) {
                Image(systemName: row.phase.symbol).foregroundStyle(row.phase.color).font(.title2)
                if row.phase.needsAttention, waiting > 1 {
                    Text("\(waiting) sessions need you")
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(row.agent.name) #\(row.number)").font(.headline)
                        Text(row.phase.title)
                    }
                }
            }
            .padding(10)
            .accessibilityElement(children: .combine)
        }
    }
}

struct AgentTray: View {
    let module: AgentsModule
    let defaults: NotchDefaults

    var body: some View {
        if module.listenerFailed {
            Text("The local connection is unavailable. Check Agents in Notch settings.")
        } else if module.rows.isEmpty {
            guidance
        } else {
            ScrollView {
                AgentSessionList(rows: module.rows)
            }
            .frame(maxHeight: 370)
        }
    }

    @ViewBuilder private var guidance: some View {
        let installed = Agent.allCases.filter { defaults.bool(forKey: $0.installedKey) && defaults.bool(forKey: $0.enabledKey, default: true) }
        let waiting = installed.filter { module.signals[$0] == nil }
        VStack(spacing: 8) {
            Image(systemName: "terminal").font(.title)
            if !waiting.isEmpty {
                ForEach(waiting, id: \.rawValue) { agent in Text(agent.waiting) }
            } else if installed.isEmpty, module.signals.isEmpty {
                Text("Install hooks in Settings › Notch › Agents to see sessions here.")
            } else {
                Text("No recent agent sessions")
            }
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}

struct AgentSessionList: View {
    let rows: [AgentSession]

    var body: some View {
        LazyVStack(spacing: 6) {
            ForEach(rows) { row in
                HStack(spacing: 10) {
                    Image(systemName: row.phase.symbol)
                        .foregroundStyle(row.phase.color)
                        .font(.title2)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(row.agent.name) #\(row.number)").font(.headline)
                        Text(row.phase.title).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Self.lastEvent(row), style: .relative)
                        .monospacedDigit()
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 12)
    }

    private static func lastEvent(_ row: AgentSession) -> Date {
        let elapsed = row.received.duration(to: .now).components
        return Date().addingTimeInterval(-Double(elapsed.seconds))
    }
}
