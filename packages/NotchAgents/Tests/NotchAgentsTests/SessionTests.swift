//
//  SessionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation
@testable import NotchAgents
import Testing

func fixtureSignal(
    _ event: HookEvent,
    _ agent: Agent = .claude,
    session: String = "fixture",
    turn: String = "one",
    extra: String = ""
) throws -> AgentSignal {
    let input = HookInvocation(owner: .development, agent: agent, event: event)
    let field = agent == .codex ? "turn_id" : "prompt_id"
    let json = """
    {"hook_event_name":"\(event.rawValue)", "session_id":"\(session)", "\(field)":"\(turn)","kind":"sampling"\(extra)}
    """
    return try #require(input.signal(from: Data(json.utf8)))
}

@Suite("Live agent state")
struct SessionTests {
    let start = ContinuousClock.now

    @Test func attentionFadesAndEventuallyExpires() throws {
        var table = AgentSessions()
        let permission = try fixtureSignal(.permission)
        #expect(table.receive(permission, at: start) == .attention)
        let reminder = try fixtureSignal(.notification, extra: #", "notification_type":"permission_prompt""#)
        #expect(table.receive(reminder, at: start) == nil)
        #expect(table.rows.first?.phase == .permission)
        table.advance(to: start + .seconds(121))
        #expect(table.rows.first?.phase == .unconfirmed)
        table.advance(to: start + .seconds(901))
        #expect(table.rows.first?.phase == .quiet)
        table.advance(to: start + .seconds(7201))
        #expect(table.rows.isEmpty)
        #expect(table.nextDeadline == nil)
    }

    @Test func lateEventsNeverEndANewerTurn() throws {
        var table = AgentSessions()
        table.receive(try fixtureSignal(.request, .codex), at: start)
        table.receive(try fixtureSignal(.request, .codex, turn: "two"), at: start)
        table.receive(try fixtureSignal(.stop, .codex), at: start)
        table.receive(try fixtureSignal(.interrupt, .codex, turn: "unknown"), at: start)
        #expect(table.rows.first?.phase == .working)
        let finished = try fixtureSignal(.stop, .codex, turn: "two")
        #expect(table.receive(finished, at: start) == .finished)
        #expect(table.receive(finished, at: start) == nil)
        table.receive(try fixtureSignal(.request, .codex, turn: "two"), at: start)
        #expect(table.rows.first?.phase == .done)
        table.advance(to: start + .seconds(601))
        #expect(table.rows.isEmpty)
    }

    @Test func sessionEndFiltersLateEventsUntilResume() throws {
        var table = AgentSessions()
        table.receive(try fixtureSignal(.submit), at: start)
        table.receive(try fixtureSignal(.end), at: start)
        table.receive(try fixtureSignal(.permission), at: start)
        #expect(table.rows.isEmpty)
        table.receive(try fixtureSignal(.start), at: start)
        #expect(table.rows.first?.phase == .ready)
        table.receive(try fixtureSignal(.submit), at: start)
        table.receive(try fixtureSignal(.start, extra: #", "source":"compact""#), at: start)
        #expect(table.rows.first?.phase == .working)
        table.receive(try fixtureSignal(.stop, extra: #", "background_tasks":[{},{}]"#), at: start)
        #expect(table.rows.first?.phase == .background(2))
    }

    @Test func codexPermissionReportsOnlyStatusAndKeepsTheParentTurn() throws {
        var table = AgentSessions()
        table.receive(try fixtureSignal(.request, .codex), at: start)
        let permission = try fixtureSignal(
            .permission,
            .codex,
            turn: "child-turn",
            extra: #", "agent_id":"child", "tool_name":"Bash","tool_input":{"command":"untrusted","description":"private"}"#
        )
        #expect(permission.turn == nil)
        let wire = try String(decoding: #require(permission.encoded()), as: UTF8.self)
        #expect(!["child", "untrusted", "private", "command", "decision", "Bash"].contains(where: wire.contains))
        #expect(table.receive(permission, at: start) == .attention)
        #expect(table.rows.first?.phase == .permission)
        table.receive(try fixtureSignal(.request, .codex), at: start)
        #expect(table.rows.first?.phase == .working)
        table.receive(try fixtureSignal(.stop, .codex), at: start)
        #expect(table.rows.first?.phase == .done)
    }

    @Test func boundedByReceiveTime() throws {
        var table = AgentSessions()
        for index in 0 ..< 35 {
            table.receive(try fixtureSignal(.start, session: String(index)), at: start + .seconds(index))
        }
        #expect(table.rows.count == 32)
        #expect(table.rows.last?.received == start + .seconds(3))
    }
}
