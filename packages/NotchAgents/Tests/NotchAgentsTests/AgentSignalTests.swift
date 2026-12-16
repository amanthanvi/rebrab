//
//  AgentSignalTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation
import Testing

@Suite("Agent helper")
struct AgentSignalTests {
    @Test func onlyHashesAndFlagsCrossTheWire() throws {
        let payload = Data("""
        {"session_id":"private", "prompt_id":"private2","cwd":"/sensitive","prompt":"private",
         "hook_event_name":"Stop","last_assistant_message":"sensitive","background_tasks":[{"command":"secret"}]}
        """.utf8)
        let input = HookInvocation(owner: .release, agent: .claude, event: .stop)
        let signal = try #require(input.signal(from: payload))
        #expect(signal.background == 1)
        #expect(signal.session?.count == 64)
        #expect(signal.turn?.count == 64)
        let bytes = try #require(signal.encoded())
        let wire = String(decoding: bytes, as: UTF8.self)
        #expect(!["private", "sensitive", "secret", "cwd", "message", "command", "prompt"].contains(where: wire.contains))
        #expect(AgentSignal.decode(bytes) == signal)
    }

    @Test func argumentsAndEventsAreClosed() {
        let invocation = HookInvocation(owner: .development, agent: .codex, event: .stop)
        #expect(HookInvocation(arguments: invocation.arguments) == invocation)
        #expect(HookInvocation(arguments: invocation.arguments + ["extra"]) == nil)
        #expect(HookInvocation(arguments: invocation.arguments.map { $0 == "Stop" ? "SessionStart" : $0 }) == nil)
        #expect(HookInvocation(arguments: invocation.arguments.map { $0.hasPrefix("com.") ? "unknown" : $0 }) == nil)
        #expect(invocation.signal(from: Data(#"{"hook_event_name":"Interrupt"}"#.utf8)) == nil)
        #expect(invocation.signal(from: Data(#"{"hook_event_name":"Stop","agent_id":"child"}"#.utf8)) == nil)
        #expect(invocation.signal(from: Data("{}".utf8)) == nil)
        #expect(invocation.signal(from: Data("[]".utf8)) == nil)
    }

    @Test func codexOnlyReportsSampling() {
        let request = HookInvocation(owner: .development, agent: .codex, event: .request)
        func sample(_ kind: String) -> AgentSignal? {
            request.signal(from: Data(#"{"hook_event_name":"PreModelRequest","kind":"\#(kind)"}"#.utf8))
        }
        #expect(sample("sampling")?.event == .request)
        #expect(sample("foreground_compaction") == nil)
    }
}
