//
//  RevealLockLinkClosedTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#8: when the app's end of the settings link closes, the settings process ends every reveal-lock
/// grant before it goes, so a preview's Unlock never outlives the app that vouched for it and an answer still on its way
/// grants nothing. The app's end is played by pipes in this process.
@MainActor
@Suite("Reveal lock across a closed settings link", .serialized, .scratchDefaults, .timeLimit(.minutes(2)))
final class RevealLockLinkClosedTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let toProcess = Pipe()
    private let fromProcess = Pipe()
    private var appEnd: SettingsLinkEndpoint?

    isolated deinit {
        appEnd?.close()
    }

    @Test("The app's end closing ends the preview's grant, refuses an answer on its way, and runs before the session's own close")
    func settingsDisconnectClearsPresentationGrants() async throws {
        let child = RevealLockFixture.gate(script, clock, try RevealLockFixture.defaults(), locking: [.hidden, .alwaysHidden])
        let preview = UUID()
        child.presentationOpened(preview)
        await child.unlockForPresentation([.hidden], presentationID: preview) {
            RevealGate.UnlockConfirmation(granted: true, deadline: self.clock.start + self.clock.elapsed + .seconds(60), lockEpoch: child.settings.epoch)
        }
        #expect(!child.isLocked(.hidden, for: preview), "the preview is unlocked over a live link")
        let generation = child.securityGeneration

        var closedAfterRelock: Bool?
        let session = SettingsProcessSession(
            navigationState: AppNavigationState(),
            side: SettingsProcessSession.ProcessSide(
                reloadSettings: { /* Not under test. */ },
                showSettings: { /* Not under test. */ },
                terminate: { /* Not under test. */ },
                features: [RevealLockSettingsLink.child { child }]
            )
        )
        session.start(input: toProcess.fileHandleForReading, output: fromProcess.fileHandleForWriting) {
            closedAfterRelock = child.securityGeneration > generation
        }
        appEnd = SettingsLinkEndpoint(input: fromProcess.fileHandleForReading, output: toProcess.fileHandleForWriting, onMessage: { _ in })

        // An answer the app sent before it went, still on its way when the link closes.
        var answering = false
        let pending = Task {
            await child.unlockForPresentation([.alwaysHidden], presentationID: preview) {
                answering = true
                _ = await settingsLinkWait { closedAfterRelock != nil }
                return RevealGate.UnlockConfirmation(granted: true, deadline: self.clock.start + self.clock.elapsed + .seconds(60), lockEpoch: child.settings.epoch)
            }
        }
        #expect(await settingsLinkWait { answering })
        appEnd?.close()
        try toProcess.fileHandleForWriting.close()
        #expect(await settingsLinkWait { closedAfterRelock != nil })
        await pending.value

        #expect(closedAfterRelock == true, "the reveal lock's grants end before the process's own close runs")
        #expect(child.securityGeneration == generation + 1, "a hard relock: every grant and answer from before ends")
        #expect(child.presentations.grants.isEmpty, "the preview's grant ended with the link")
        #expect(child.isLocked(.hidden, for: preview) && child.isLocked(.alwaysHidden, for: preview), "and the answer on its way granted nothing")
        #expect(child.sectionGrants.isEmpty && child.itemGrants.isEmpty)
        #expect(script.asked == 0, "the settings process never asks for itself")
        _ = session
    }
}
