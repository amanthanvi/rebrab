//
//  RevealLockLinkWiringTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#8: the reveal lock's share of the link as the app builds it, `RevealLockSettingsLink.app(_:)`
/// on an `AppState`, sends what the settings process acts on. A benign relock goes out as `relocked` with the sections
/// it kept, and a revocation as `revoked`, in the app's order. The app's settings host is a stand-in whose link is a
/// pair of pipes, read at the other end as the settings process reads them; no process starts and nothing is shown.
@MainActor
@Suite("Reveal lock: the app's own link wiring", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
final class RevealLockLinkWiringTests {
    private let toProcess = Pipe()
    private let fromProcess = Pipe()
    private var ends: [SettingsLinkEndpoint] = []

    isolated deinit {
        ends.forEach { $0.close() }
    }

    @Test("A benign relock sends relocked with the sections kept, and a revocation sends revoked, in that order")
    func appSendsBothStatuses() async throws {
        let host = SettingsProcessHost(
            app: SettingsProcessHost.AppSide(
                reloadSettings: { /* Not under test. */ },
                openInApp: { _ in /* Not under test. */ },
                pageChanged: { _ in /* Not under test. */ },
                quit: { /* Not under test. */ },
            ),
            isEnabled: { false },
            launch: { _, _ in throw CocoaError(.featureUnsupported) }
        )
        let appState = AppState.$settingsProcessHostForTesting.withValue(host) {
            let appState = AppState()
            _ = appState.settingsProcessHost
            return appState
        }
        #expect(appState.settingsProcessHost === host)
        let appEnd = SettingsLinkEndpoint(input: fromProcess.fileHandleForReading, output: toProcess.fileHandleForWriting, onMessage: { _ in })
        host.link = appEnd
        var received: [(topic: String, payload: Data)] = []
        let processEnd = SettingsLinkEndpoint(input: toProcess.fileHandleForReading, output: fromProcess.fileHandleForWriting, onMessage: { message in
            if case let .status(topic, payload) = message, topic.hasPrefix("revealLock.") {
                received.append((topic, payload))
            }
        })
        ends = [appEnd, processEnd]

        _ = RevealLockSettingsLink.app(appState)
        let gate = appState.menuBarManager.revealGate
        gate.relock(keeping: [.hidden])
        gate.noteZenStarted()

        #expect(await settingsLinkWait(timeout: .seconds(10)) { received.count >= 2 }, "both statuses reached the settings process")
        #expect(received.map(\.topic) == [RevealLockSettingsLink.relocked, RevealLockSettingsLink.revoked], "each under its own topic, in order")
        let kept = received.first { $0.topic == RevealLockSettingsLink.relocked }.flatMap { SettingsLinkPayload.decode([MenuBarSectionName].self, from: $0.payload) }
        #expect(kept == [.hidden], "relocked carries the sections the relock kept")
        #expect(received.last?.payload == Data(), "revoked carries nothing")
    }
}
