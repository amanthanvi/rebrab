//
//  ProfileSwitchBacklogTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// A switch made before the Scripts module listens still reaches it, once, and only while recent.
@Suite("Profile switch backlog")
struct ProfileSwitchBacklogTests {
    private let start = ContinuousClock.now
    private let work = ProfileSwitch(profileID: UUID(), profileName: "Work", previousProfileID: nil, previousProfileName: nil)
    private let home = ProfileSwitch(profileID: UUID(), profileName: "Home", previousProfileID: nil, previousProfileName: nil)

    @Test("A switch before the module listens is held, then sent in order once verified running")
    func holdsUntilListening() {
        var backlog = ProfileSwitchBacklog()
        backlog.setEnabled(true)
        let sendsWill = backlog.shouldSend(.willApply, work, at: start)
        let sendsDid = backlog.shouldSend(.didApply, work, at: start)
        #expect(!sendsWill && !sendsDid)

        // Sol B6 / Carbon 3: listening while NOT verified running is ignored and never drains.
        #expect(backlog.moduleListening(at: start + .seconds(1)).isEmpty)
        #expect(!backlog.isListening)

        backlog.setModuleRunning(true)
        let sent = backlog.moduleListening(at: start + .seconds(2))
        #expect(sent.map(\.phase) == [.willApply, .didApply])
        #expect(sent.map(\.event) == [work, work])
        let sentAgain = backlog.moduleListening(at: start + .seconds(3))
        #expect(sentAgain.isEmpty, "sent once")
    }

    @Test("Once the module is verified running and listens, switches go out straight away")
    func sendsWhileListening() {
        var backlog = ProfileSwitchBacklog()
        backlog.setEnabled(true)
        backlog.setModuleRunning(true)
        _ = backlog.moduleListening(at: start)
        let sendsWill = backlog.shouldSend(.willApply, work, at: start)
        let sendsDid = backlog.shouldSend(.didApply, work, at: start)
        #expect(sendsWill && sendsDid)
    }

    @Test("Disable drops held phases and ignores switches made while off")
    func dropsDisabledWork() {
        var backlog = ProfileSwitchBacklog()
        let sendsBeforeFirstEnable = backlog.shouldSend(.willApply, work, at: start)
        backlog.setEnabled(true)
        let sendsBeforeListening = backlog.shouldSend(.willApply, work, at: start)
        backlog.setEnabled(false)
        let sendsAfterDisable = backlog.shouldSend(.didApply, work, at: start)
        let replayWhileDisabled = backlog.moduleListening(at: start)
        let sendsWhileDisabled = backlog.shouldSend(.willApply, home, at: start)
        backlog.setEnabled(true)
        backlog.setModuleRunning(true)
        let sendsAfterEnable = backlog.shouldSend(.didApply, home, at: start)
        let replayAfterEnable = backlog.moduleListening(at: start)

        #expect(!sendsBeforeFirstEnable && !sendsBeforeListening)
        #expect(!sendsAfterDisable && !sendsWhileDisabled)
        #expect(replayWhileDisabled.isEmpty)
        #expect(!sendsAfterEnable)
        #expect(replayAfterEnable.map(\.event) == [home])
    }

    @Test("Only the latest switch is held")
    func keepsLatestSwitch() {
        var backlog = ProfileSwitchBacklog()
        backlog.setEnabled(true)
        _ = backlog.shouldSend(.willApply, work, at: start)
        _ = backlog.shouldSend(.didApply, work, at: start)
        _ = backlog.shouldSend(.willApply, home, at: start)
        _ = backlog.shouldSend(.didApply, home, at: start)
        backlog.setModuleRunning(true)
        let sent = backlog.moduleListening(at: start)
        #expect(sent.map(\.event) == [home, home])
    }

    @Test("A held switch older than a minute is dropped")
    func dropsStaleSwitch() {
        var backlog = ProfileSwitchBacklog()
        backlog.setEnabled(true)
        _ = backlog.shouldSend(.willApply, work, at: start)
        backlog.setModuleRunning(true)
        let sent = backlog.moduleListening(at: start + .seconds(61))
        #expect(sent.isEmpty)
    }

    @Test("After the module leaves running or quits, switches wait until verified running again")
    func holdsAfterQuit() {
        var backlog = ProfileSwitchBacklog()
        backlog.setEnabled(true)
        backlog.setModuleRunning(true)
        _ = backlog.moduleListening(at: start)
        backlog.setModuleRunning(false)
        #expect(!backlog.isListening)
        let sends = backlog.shouldSend(.willApply, work, at: start)
        #expect(!sends)
        #expect(backlog.moduleListening(at: start).isEmpty, "Stopping or launching notifications must not drain")
        #expect(!backlog.isListening)
        backlog.setModuleRunning(true)
        let sent = backlog.moduleListening(at: start)
        #expect(sent.map(\.event) == [work])
    }
}
