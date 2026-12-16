//
//  TriggerPauseChannelTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Testing
@testable import ThawModuleKit

@MainActor
@Suite("Trigger pause on the authenticated module socket")
struct TriggerPauseChannelTests {
    @Test("A real socket exchanges hello, hold sync and epoch change, then drops both peers on disconnect")
    func roundTrip() async throws {
        let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = try #require(AnchoredTeam.ownHostIncarnation())
        let name = "t.\(UUID().uuidString.prefix(8))"
        var ready: ModuleEventServer.TriggerPeer?
        var received: [Data] = []
        let server = ModuleEventServer(
            configuration: .init(
                hostBundleIdentifier: name, applicationSupport: root, temporaryDirectory: root,
                authenticator: { token in
                    guard let peer = AnchoredTeam.ofAuditToken(token) else { return .deny("test") }
                    return .allow(.init(role: .triggers, identity: peer, startTime: nil))
                }
            ),
            triggerChannel: .init(ready: { ready = $0 }, receive: { _, line in received.append(line) })
        )
        try #require(server.start())
        defer { server.stop() }
        var epochs: [UUID] = []
        var acknowledgments = 0
        var commands: [TriggerControlCommand] = []
        let client = ModuleEventClient(
            configuration: .init(
                role: .triggers, hostBundleIdentifier: name, hostProcessIdentifier: host.pid, socketPathHint: server.socketPath,
                moduleBundleURL: nil, applicationSupport: root, temporaryDirectory: root, watchRunningApps: false,
                authenticator: { token in
                    guard let peer = AnchoredTeam.ofAuditToken(token) else { return .deny("test") }
                    return .allow(.init(pid: peer.pid, startTime: ModuleHostLink.Environment.processStartTime(peer.pid), pidVersion: peer.pidVersion))
                }
            ),
            onPause: { message in
                switch message {
                case let .state(wire, _): epochs.append(wire.epoch)
                case .acknowledgment: acknowledgments += 1
                case let .command(_, command, _): commands.append(command)
                }
            }
        )
        client.start()
        defer { client.stop() }
        for _ in 0 ..< 200 where ready == nil { try await Task.sleep(for: .milliseconds(20)) }
        let peer = try #require(ready)
        #expect(server.isCurrentTrigger(peer))
        let wire = try #require(TriggerPauseWire(role: .triggers, incarnation: peer.incarnation, host: host, connectionID: peer.connectionID, epoch: UUID()))
        server.sendPause(to: peer) { wire.encodeHello(sequence: $0, zen: false) }
        for _ in 0 ..< 100 where epochs.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try #require(client.isCurrent(wire))
        let snapshot = try TriggerHoldSnapshot([])
        let pair = try #require(wire.encodeSync(revision: 1, desired: snapshot, eligible: snapshot))
        client.sendSync(wire, desired: pair.desired, eligibility: pair.eligibility)
        for _ in 0 ..< 100 where received.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        try #require(received.count == 2)
        let first = try #require(wire.decodeSync(from: received[0], after: 0))
        #expect(first.complete(with: received[1])?.desired == snapshot)
        server.sendPause(to: peer) { wire.encodeSyncAck(sequence: $0, revision: 1, desired: snapshot, retained: snapshot) }
        for _ in 0 ..< 100 where acknowledgments == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(acknowledgments == 1)
        let choice = TriggerRunChoice(id: UUID(), title: "Focus", token: UUID())
        client.sendControls(.choices([choice]), on: wire)
        for _ in 0 ..< 100 where received.count < 3 { try await Task.sleep(for: .milliseconds(20)) }
        try #require(received.count == 3)
        #expect(wire.decodeControls(from: received[2]) == .choices([choice]))
        let command = TriggerControlCommand.run(id: choice.id, token: choice.token)
        server.sendPause(to: peer) { wire.encodeCommand(command, sequence: $0, issued: .now) }
        for _ in 0 ..< 100 where commands.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(commands == [command])
        let next = UUID()
        server.sendPause(to: peer) { wire.encodeEpoch(next, sequence: $0, zen: true) }
        for _ in 0 ..< 100 where epochs.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(epochs == [wire.epoch, next])
        #expect(!client.isCurrent(wire))
        client.stop()
        for _ in 0 ..< 100 where server.isCurrentTrigger(peer) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!server.isCurrentTrigger(peer))
    }
}
