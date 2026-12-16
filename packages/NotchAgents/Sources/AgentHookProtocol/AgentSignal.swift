//
//  AgentSignal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

package enum HookOwner: String, Sendable {
    case release = "com.amanthanvi.rebrab"
    case development = "com.amanthanvi.rebrab.dev"
}

package enum Agent: String, CaseIterable, Codable, Sendable {
    case claude
    case codex

    package var events: [HookEvent] {
        switch self {
        case .claude: [.start, .submit, .permission, .notification, .stop, .failure, .end]
        // All Codex handlers must remain asynchronous. Only synchronous
        // permission handlers can affect an approval decision.
        case .codex: [.permission, .stop, .interrupt, .request]
        }
    }
}

package enum HookEvent: String, Codable, Sendable {
    case start = "SessionStart"
    case submit = "UserPromptSubmit"
    case permission = "PermissionRequest"
    case notification = "Notification"
    case stop = "Stop"
    case failure = "StopFailure"
    case end = "SessionEnd"
    case interrupt = "Interrupt"
    case request = "PreModelRequest"

    package var matcher: String? {
        switch self {
        case .start: "startup|resume|clear|compact|fork"
        case .notification: "permission_prompt|elicitation_dialog|elicitation_url_dialog|agent_needs_input"
        default: nil
        }
    }
}

package struct HookInvocation: Equatable, Sendable {
    package static let marker = "--rebrab-agent-hook-v1"

    package let owner: HookOwner
    package let agent: Agent
    package let event: HookEvent

    package init(owner: HookOwner, agent: Agent, event: HookEvent) {
        self.owner = owner
        self.agent = agent
        self.event = event
    }

    package var arguments: [String] {
        ["emit", Self.marker, "--owner", owner.rawValue, "--agent", agent.rawValue, "--event", event.rawValue]
    }

    package init?(arguments: [String]) {
        guard arguments.count == 8,
              let owner = HookOwner(rawValue: arguments[3]),
              let agent = Agent(rawValue: arguments[5]),
              let event = HookEvent(rawValue: arguments[7]),
              agent.events.contains(event)
        else { return nil }
        self.init(owner: owner, agent: agent, event: event)
        guard arguments == self.arguments else { return nil }
    }

    /// Only a closed set of flags, counts and hashed identifiers may leave this process.
    package func signal(from data: Data) -> AgentSignal? {
        guard data.count <= HookFrame.limit,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["hook_event_name"] as? String == event.rawValue
        else { return nil }
        let subagent = object["agent_id"] is String
        if agent == .codex, subagent, event != .permission { return nil }
        if event == .request, object["kind"] as? String != "sampling" { return nil }
        let notification = object["notification_type"] as? String
        if event == .notification {
            guard let notification, event.matcher?.split(separator: "|").contains(Substring(notification)) == true else { return nil }
        }
        let background = event == .stop && agent == .claude ? (object["background_tasks"] as? [Any])?.count : nil
        return AgentSignal(
            agent: agent,
            event: event,
            session: digest(object["session_id"]),
            turn: subagent ? nil : digest(object[agent == .codex ? "turn_id" : "prompt_id"]),
            compact: event == .start && object["source"] as? String == "compact",
            permission: event == .permission || (event == .notification && notification == "permission_prompt"),
            background: min(background ?? 0, 99)
        )
    }

    private func digest(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        let input = Data("rebrab-agent-v1|\(agent.rawValue)|\(value)".utf8)
        return SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }
}

/// The app revalidates even these fields. A process running under this user can send forged messages.
package struct AgentSignal: Codable, Equatable, Sendable {
    package let agent: Agent
    package let event: HookEvent
    package let session: String?
    package let turn: String?
    package let compact: Bool
    package let permission: Bool
    package let background: Int

    package func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    package static func decode(_ data: Data) -> Self? {
        guard data.count < 16384, let message = try? JSONDecoder().decode(Self.self, from: data),
              message.agent.events.contains(message.event), (0 ... 99).contains(message.background)
        else { return nil }
        for hash in [message.session, message.turn].compactMap(\.self) {
            guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) }) else { return nil }
        }
        return message
    }
}

/// Finds the end of a possibly multi-line object without waiting for the agent to close stdin.
/// Foundation validates the actual JSON after the size and depth checks.
package struct HookFrame {
    package static let limit = 1 << 20
    private var buffer = Data()
    private var depth = 0
    private var quoted = false
    private var escaped = false
    private var finished = false

    package init() {}

    package mutating func append(_ bytes: ArraySlice<UInt8>) -> Data? {
        guard !finished else { return nil }
        for byte in bytes {
            buffer.append(byte)
            if buffer.count > Self.limit {
                finished = true
                return nil
            }
            if quoted {
                if !escaped, byte == 34 { quoted = false }
                escaped = !escaped && byte == 92
            } else if byte == 34 {
                quoted = true
            } else if byte == 123 || byte == 91 {
                depth += 1
                if depth > 32 {
                    finished = true
                    return nil
                }
            } else if byte == 125 || byte == 93 {
                depth -= 1
                if depth <= 0 {
                    finished = true
                    return buffer
                }
            }
        }
        return nil
    }
}
