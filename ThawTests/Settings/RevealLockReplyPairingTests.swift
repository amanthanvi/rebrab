//
//  RevealLockReplyPairingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#8: the settings process's Unlock pairs each of the app's answers with the request that asked by
/// its ID (`SettingsRemote.answered`), so answers that come back out of order each go to their own preview, and one
/// whose ID no request holds goes to none.
@MainActor
@Suite("Reveal lock: each Settings answer reaches its own Unlock", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockReplyPairingTests {
    private let clock = RevealLockClock()

    private func confirmation(_ granted: Bool, _ gate: RevealGate) throws -> Data {
        let answer = granted
            ? RevealGate.UnlockConfirmation(granted: true, deadline: clock.start + clock.elapsed + .seconds(60), lockEpoch: gate.settings.epoch)
            : .denied
        return try #require(SettingsLinkPayload.encode(answer))
    }

    @Test("Two previews' Unlocks answered out of order each get their own answer, and an answer with an unknown ID gives none")
    func answersPairWithTheirRequests() async throws {
        let child = RevealLockFixture.gate(RevealLockScript(), clock, try RevealLockFixture.defaults(), locking: [.hidden, .alwaysHidden])
        var sent: [UUID] = []
        let remote = SettingsRemote(send: { message in
            if case let .request(id, name, _) = message, name == RevealLockSettingsLink.confirm {
                sent.append(id)
            }
        })
        let first = UUID()
        let second = UUID()
        child.presentationOpened(first)
        child.presentationOpened(second)
        var answered: [UUID] = []
        func ask(_ wanted: MenuBarSectionName, for id: UUID) -> Task<Void, Never> {
            Task {
                await child.unlockForPresentation([wanted], presentationID: id) {
                    let answer = await RevealLockSettingsLink.confirmUnlock(remote: remote)
                    answered.append(id)
                    return answer
                }
            }
        }
        // One at a time, so the requests' order on the link says whose each is.
        let asksFirst = ask(.hidden, for: first)
        #expect(await settingsLinkWait(timeout: .seconds(10)) { sent.count == 1 })
        let asksSecond = ask(.alwaysHidden, for: second)
        #expect(await settingsLinkWait(timeout: .seconds(10)) { sent.count == 2 })
        let firstRequest = try #require(sent.first)
        let secondRequest = try #require(sent.last)

        remote.answered(id: UUID(), payload: try confirmation(true, child), failure: nil)
        await RevealLockFixture.yield { !answered.isEmpty }
        #expect(answered.isEmpty, "an answer no request asked for resumes none")

        remote.answered(id: secondRequest, payload: try confirmation(true, child), failure: nil)
        await asksSecond.value
        #expect(answered == [second], "the second request's answer went to the second preview")
        #expect(!child.isLocked(.alwaysHidden, for: second))

        remote.answered(id: firstRequest, payload: try confirmation(false, child), failure: nil)
        await asksFirst.value
        #expect(answered == [second, first])
        #expect(child.isLocked(.hidden, for: first), "the first preview's own answer said no")
        #expect(child.presentations.grants[first] == nil)
        #expect(child.presentations.grants.keys.sorted { $0.uuidString < $1.uuidString } == [second], "the second's yes went to the second alone")
        #expect(child.isLocked(.hidden) && child.isLocked(.alwaysHidden), "and no global grant")
    }
}
