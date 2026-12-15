//
//  RevealLockRelockForwardTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#8: a benign relock in the app (a section hid, a Rebrab Bar closed) ends the settings process's
/// preview grants for the sections it didn't keep, as it ends the app's own presentations' grants. Like the app's
/// relock, it bumps no security generation. The app's gate sends through `RevealLockSettingsLink.app`'s hook onto real
/// pipes, and the settings process's session reads them.
@MainActor
@Suite("Reveal lock: the app's benign relock across the settings link", .serialized, .scratchDefaults, .timeLimit(.minutes(2)))
final class RevealLockRelockForwardTests {
    private let clock = RevealLockClock()
    private let toProcess = Pipe()
    private let fromProcess = Pipe()
    private var appEnd: SettingsLinkEndpoint?
    private var session: SettingsProcessSession?

    isolated deinit {
        appEnd?.close()
    }

    /// The app's gate and the settings process's, with a preview in the settings process unlocked for both hidden
    /// sections, and the app's gate hooked to the link as the app hooks it.
    private func linkedGates() async throws -> (app: RevealGate, child: RevealGate, preview: UUID) {
        let app = RevealLockFixture.gate(RevealLockScript(), clock, try RevealLockFixture.defaults(), locking: [.hidden, .alwaysHidden])
        let child = RevealLockFixture.gate(RevealLockScript(), clock, try RevealLockFixture.defaults(), locking: [.hidden, .alwaysHidden])
        let session = SettingsProcessSession(
            navigationState: AppNavigationState(),
            side: SettingsProcessSession.ProcessSide(
                reloadSettings: { /* Not under test. */ },
                showSettings: { /* Not under test. */ },
                terminate: { /* Not under test. */ },
                features: [RevealLockSettingsLink.child { child }]
            )
        )
        session.start(input: toProcess.fileHandleForReading, output: fromProcess.fileHandleForWriting) { /* Not under test. */ }
        self.session = session
        let appEnd = SettingsLinkEndpoint(input: fromProcess.fileHandleForReading, output: toProcess.fileHandleForWriting, onMessage: { _ in })
        self.appEnd = appEnd
        _ = RevealLockSettingsLink.app(gate: { app }, sendRelock: { kept in
            appEnd.send(.status(topic: RevealLockSettingsLink.relocked, payload: SettingsLinkPayload.encode(kept) ?? Data()))
        })

        let preview = UUID()
        child.presentationOpened(preview)
        await child.unlockForPresentation([.hidden, .alwaysHidden], presentationID: preview) {
            RevealGate.UnlockConfirmation(granted: true, deadline: self.clock.start + self.clock.elapsed + .seconds(60), lockEpoch: child.settings.epoch)
        }
        #expect(!child.isLocked(.hidden, for: preview) && !child.isLocked(.alwaysHidden, for: preview), "the preview is unlocked over a live link")
        return (app, child, preview)
    }

    @Test("A relock in the app that keeps nothing ends the preview's Unlock in the settings process, with no new security generation")
    func relockKeepingNothingEndsThePreviewsGrant() async throws {
        let (app, child, preview) = try await linkedGates()
        let generation = child.securityGeneration

        app.relock()

        #expect(await settingsLinkWait(timeout: .seconds(15)) { child.isLocked(.hidden, for: preview) }, "the app's relock reached the settings process")
        #expect(child.isLocked(.alwaysHidden, for: preview))
        #expect(child.presentations.grants.isEmpty)
        #expect(child.presentations.isOpen(preview), "the preview stays open; only its grant ended")
        #expect(child.securityGeneration == generation, "benign, as in the app")
        #expect(child.appRevocationCount == 0, "not a revocation: an answer on its way is untouched, as in the app")
    }

    @Test("A relock in the app that keeps Hidden ends only Always Hidden's Unlock in the settings process")
    func relockKeepingHiddenKeepsItsGrant() async throws {
        let (app, child, preview) = try await linkedGates()
        let generation = child.securityGeneration

        app.relock(keeping: [.hidden])

        #expect(await settingsLinkWait(timeout: .seconds(15)) { child.isLocked(.alwaysHidden, for: preview) }, "the app's relock reached the settings process")
        #expect(!child.isLocked(.hidden, for: preview), "Hidden was kept")
        #expect(child.presentations.grants[preview].map { Set($0.keys) } == [.hidden])
        #expect(child.securityGeneration == generation)
    }
}
