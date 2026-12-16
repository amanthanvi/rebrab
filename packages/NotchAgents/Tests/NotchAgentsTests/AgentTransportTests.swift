//
//  AgentTransportTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Darwin
import Foundation
@testable import NotchAgents
import NotchModuleTestSupport
import Testing

@MainActor
@Suite("Agent transport")
struct AgentTransportTests {
    @Test(arguments: Agent.allCases) func boundedSocketAndLifecycle(agent: Agent) async throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let recorder = try ContextRecorder(module: "agents")
        defer { recorder.tearDown() }
        let socket = fixture.socket
        let host = AgentsHost(owner: .release, socket: socket, helper: fixture.helper, support: fixture.support)
        let module = AgentsModule(host: host)
        recorder.context.defaults.set(true, forKey: agent.installedKey)
        try module.start(context: recorder.context)
        defer { module.stop() }
        try await until { socket.node != nil || module.listenerFailed }
        #expect(!module.listenerFailed)
        #expect(socket.privateDirectory)
        #expect(socket.node != nil)
        let input = Pipe()
        let payload = Data(#"{"hook_event_name":"PermissionRequest","session_id":"fixture","tool_input":{"command":"private"}}"#.utf8)
        try input.fileHandleForWriting.write(contentsOf: payload)
        try input.fileHandleForWriting.close()
        let invocation = HookInvocation(owner: .release, agent: agent, event: .permission)
        HookForwarder.forward(invocation, to: socket, input: input.fileHandleForReading.fileDescriptor)
        try input.fileHandleForReading.close()
        try await until { module.signals[agent] != nil }
        #expect(module.primary?.phase == .permission)
        #expect(module.notice == .attention)
        #expect(recorder.published.last?.expiresAt == recorder.now.addingTimeInterval(15))
        #expect(recorder.permissionRequests.isEmpty)
        #expect(recorder.networkReads == 0)
        #expect(recorder.logs.allSatisfy { !$0.message.contains("fixture") })
        let other = AgentsModule(host: host)
        try other.start(context: recorder.context)
        defer { other.stop() }
        try await until { other.listenerFailed }
        #expect(socket.node != nil)
        module.stop()
        try await until { socket.node == nil }
        #expect(module.rows.isEmpty)
        #expect(module.trayPage == nil)
        #expect(Set(recorder.ended.map(\.key)) == ["session", "banner"])
    }

    @Test func refusesNonSocketAndBroadPermissions() async throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let socket = fixture.socket
        #expect(mkdir(socket.directory, 0o700) == 0)
        let path = URL(filePath: socket.path)
        try Data([1]).write(to: path)
        var failed = false
        let listener = AgentListener(socket: socket) { if case .failed = $0 { failed = true } }
        listener.start()
        try await until { failed }
        listener.stop()
        #expect(try Data(contentsOf: path) == Data([1]))
        #expect(socket.connectToListener() == nil)
        #expect(chmod(socket.directory, 0o755) == 0)
        #expect(!socket.privateDirectory)
        let long = AgentSocket(directory: String(repeating: "x", count: 120))
        #expect(throws: POSIXError.self) { try long.open(listening: true) }
    }

    @Test func reclaimsOnlyAStaleSocketAndPreservesAReplacement() async throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let socket = fixture.socket
        #expect(mkdir(socket.directory, 0o700) == 0)
        let stale = try socket.open(listening: true)
        #expect(chmod(socket.path, 0o600) == 0)
        close(stale)
        var listening = false
        var received: [AgentSignal] = []
        let listener = AgentListener(socket: socket) {
            switch $0 {
            case .failed: Issue.record("Unexpected listener failure")
            case .listening: listening = true
            case let .signals(batch): received.append(contentsOf: batch)
            }
        }
        listener.start()
        defer { listener.stop() }
        try await until { listening }
        let stalled = try (0 ..< 4).map { _ in try #require(socket.connectToListener()) }
        defer { for peer in stalled { close(peer) } }
        let invalid = try #require(socket.connectToListener())
        let bytes = Array("bad\nbad\n".utf8)
        _ = write(invalid, bytes, bytes.count)
        close(invalid)
        let valid = try #require(socket.connectToListener())
        let stop = try fixtureSignal(.stop)
        AgentSocket.send(stop, to: valid)
        close(valid)
        try await until { received == [stop] }
        let current = try #require(socket.node)
        #expect(unlink(socket.path) == 0)
        let replacement = URL(filePath: socket.path)
        try Data([42]).write(to: replacement)
        socket.unlinkIfUnchanged(current)
        #expect(try Data(contentsOf: replacement) == Data([42]))
    }

    @Test func frameHandlesEscapesLimitsAndSplitReads() throws {
        var frame = HookFrame()
        let bytes = Array(#"{"hook_event_name":"Stop","session_id":"xyz","prompt":"\"}"}"#.utf8)
        #expect(frame.append(bytes.prefix(32)) == nil)
        #expect(frame.append(bytes.dropFirst(32)) == Data(bytes))
        #expect(frame.append(bytes[...]) == nil)
        var deep = HookFrame()
        #expect(deep.append(Array((String(repeating: "[", count: 33) + String(repeating: "]", count: 33)).utf8)[...]) == nil)
        var huge = HookFrame()
        let large = Array((#"{"prompt":""# + String(repeating: "x", count: HookFrame.limit) + #""}"#).utf8)
        #expect(huge.append(large[...]) == nil)
    }

    private func until(line: Int = #line, _ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), "wait failed at line \(line)")
    }
}
