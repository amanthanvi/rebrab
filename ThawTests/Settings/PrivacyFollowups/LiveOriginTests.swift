//
//  LiveOriginTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A14: a Reset the settings process asked for runs only if that process is still the live link when it reaches the
/// head of Troubleshooting's queue, and only that process hears how it ended (#415, W-APP).
@MainActor
@Suite("New Privacy edits require the live origin (A14)", .serialized, .scratchDefaults)
struct LiveOriginTests {
    @Test("A Reset whose settings process went away while it waited never starts and answers nobody")
    func newPrivacyEditsRequireTheLiveOrigin() async throws {
        let harness = ToolsResetHarness {}
        var live = true
        // The first task holds the queue while the origin retires.
        harness.reset = { live = false }
        let first = try harness.requestReset { true }
        _ = try harness.requestReset { live }
        #expect(await settingsLinkWait { harness.sent.count == 2 })
        await mainActorQueueDrained()
        #expect(harness.resets == 1, "the queued reset never started")
        #expect(harness.sent.map(\.request) == [first, first])
    }

    @Test("A started Reset runs once; its answer goes only to its origin, not a replacement")
    func startedResetAnswersOnlyItsOrigin() async throws {
        var live = true
        let harness = ToolsResetHarness {}
        harness.reset = { live = false }
        _ = try harness.requestReset { live }
        #expect(await settingsLinkWait { harness.resets == 1 })
        await mainActorQueueDrained()
        #expect(harness.resets == 1)
        #expect(harness.sent.isEmpty, "the retired origin hears nothing, and no one else does")

        // A live origin hears the result.
        live = true
        harness.reset = {}
        let request = try harness.requestReset { true }
        #expect(await settingsLinkWait { harness.sent.count == 2 })
        #expect(harness.sent.map(\.request) == [request, request])
    }

    @Test("The host gives a command its origin, which stops being live once that settings process ends")
    func hostPassesTheCommandOrigin() async throws {
        let first = Peer()
        let replacement = Peer()
        var peers = [first, replacement]
        var origins: [SettingsCommandOrigin] = []
        var oldEnded: (@Sendable (Int32) -> Void)?
        let feature = SettingsAppFeature(originCommands: ["probe": { _, origin in origins.append(origin) }])
        let host = SettingsProcessHost(
            app: .init(
                reloadSettings: {}, openInApp: { _ in }, pageChanged: { _ in }, quit: {},
                features: [feature]
            ),
            isEnabled: { true },
            launch: { _, onEnd in
                let peer = peers.removeFirst()
                if peer === first { oldEnded = onEnd }
                peer.connect()
                return .init(
                    processIdentifier: -1, isRunning: { true },
                    fromChild: peer.fromPeer.fileHandleForReading, toChild: peer.toPeer.fileHandleForWriting
                )
            }
        )
        defer {
            first.close()
            replacement.close()
        }
        #expect(host.show(pane: "General", simpleMode: false))
        first.end?.send(.command(name: "probe", payload: Data()))
        #expect(await settingsLinkWait { origins.count == 1 })
        let origin = try #require(origins.first)
        #expect(origin.isLive())

        oldEnded?(0)
        #expect(await settingsLinkWait { !host.isLinked })
        #expect(!origin.isLive())
        #expect(host.show(pane: "General", simpleMode: false))
        #expect(await settingsLinkWait { host.isLinked && replacement.end != nil })
        #expect(!origin.isLive(), "a replacement settings process is not the origin")
    }

    @Test("Off or End from a settings process that has gone writes nothing, revokes nothing and answers no one",
          arguments: [ApprovalsSettingsLink.Edit.setSwitch(on: false), .endAccess])
    func retiredOriginEditDoesNothing(_ edit: ApprovalsSettingsLink.Edit) async throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let stores = PrivacyStores()
        let held = PrivacyRequests.stranger("held")
        stores.grants.give(held, .read)
        let epoch = stores.grants.epoch
        var writes = 0
        let privacy = ApprovalsSettingsLink.app(context: stores.context(write: { value, key in
            writes += 1
            Defaults.set(value, forKey: key)
        }))
        let first = Peer()
        let replacement = Peer()
        var peers = [first, replacement]
        var oldEnded: (@Sendable (Int32) -> Void)?
        let host = SettingsProcessHost(
            app: .init(
                reloadSettings: {}, openInApp: { _ in }, pageChanged: { _ in }, quit: {},
                features: [privacy]
            ),
            isEnabled: { true },
            launch: { _, onEnd in
                let peer = peers.removeFirst()
                if peer === first { oldEnded = onEnd }
                peer.connect()
                return .init(
                    processIdentifier: -1, isRunning: { true },
                    fromChild: peer.fromPeer.fileHandleForReading, toChild: peer.toPeer.fileHandleForWriting
                )
            }
        )
        defer {
            first.close()
            replacement.close()
        }
        #expect(host.show(pane: "Privacy", simpleMode: false))
        #expect(await settingsLinkWait { host.isLinked && first.end != nil })
        let retired = try #require(host.link)
        oldEnded?(0)
        #expect(await settingsLinkWait { !host.isLinked })
        #expect(host.show(pane: "Privacy", simpleMode: false))
        #expect(await settingsLinkWait { host.isLinked && replacement.end != nil })

        let message = SettingsLinkMessage.request(
            id: UUID(), name: ApprovalsSettingsLink.edit, payload: try #require(SettingsLinkPayload.encode(edit))
        )
        // Through the host's routing, past it to the answer's own origin check, and down the old pipe.
        for generation in 0 ... 3 {
            host.receive(message, from: retired, generation: generation)
            host.receiveActive(message, from: retired, generation: generation)
        }
        first.end?.send(message)
        await mainActorQueueDrained()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(writes == 0 && Defaults.bool(forKey: .settingsURIEnabled))
        #expect(stores.grants.epoch == epoch && stores.grants.allows(held, .read))
        #expect(first.replies == 0 && replacement.replies == 0)
    }
}

/// A stand-in settings process's end of the pipes.
@MainActor
private final class Peer {
    let toPeer = Pipe()
    let fromPeer = Pipe()
    private(set) var end: SettingsLinkEndpoint?
    private(set) var replies = 0

    func connect() {
        end = SettingsLinkEndpoint(input: toPeer.fileHandleForReading, output: fromPeer.fileHandleForWriting) { [weak self] message in
            if case .reply = message { self?.replies += 1 }
        }
    }

    func close() {
        end?.close()
    }
}
