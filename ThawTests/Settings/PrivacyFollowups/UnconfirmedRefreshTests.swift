//
//  UnconfirmedRefreshTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A12: an action whose effect can't be confirmed, in the app or across the link, is marked unconfirmed for its own
/// target; Refresh reads the app's state without replaying or inferring anything (#415).
@MainActor
@Suite("All unconfirmed actions can refresh without replay (A12)", .serialized, .scratchDefaults)
struct UnconfirmedRefreshTests {
    typealias Link = ApprovalsSettingsLink

    private struct WriteFailed: Error {}

    @Test("A switch edit that throws after its effect in the app is unconfirmed, and Refresh only reads")
    func inAppThrowIsUnconfirmed() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        let context = stores.context(write: { _, _ in throw WriteFailed() })
        var installed: [Link.Snapshot] = []
        let coordinator = PrivacyApprovalsCoordinator(
            isDetached: false,
            editInApp: { try Link.editInApp($0, context: context) },
            readInApp: { Link.appSnapshot(context: context) },
            install: { installed.append($0) }
        )
        coordinator.paneDidAppear()

        #expect(!coordinator.submit(.setSwitch(on: false)))
        #expect(coordinator.unconfirmed.map(\.target) == [.switchControl])
        #expect(coordinator.unconfirmed.first?.switchOn == false)
        #expect(coordinator.hasAnyUnconfirmed && coordinator.errorMessage == nil, "uncertainty, not a toast")
        #expect(stores.grants.epoch == 1, "access ended before the write failed")

        // A grant given since must survive Refresh: nothing is replayed or inferred.
        let sender = PrivacyRequests.sender("com.example.after")
        stores.grants.give(sender, .press)
        #expect(coordinator.canRefresh)
        coordinator.refresh()
        #expect(installed.last == .init(rows: [], isEnabled: true))
        #expect(coordinator.unconfirmed.map(\.target) == [.switchControl], "a read never resolves it")
        #expect(stores.grants.epoch == 1 && stores.grants.allows(sender, .press))
    }

    @Test("A lost detached answer is unconfirmed for End; Refresh asks for a snapshot, never the edit again")
    func lostDetachedAnswerIsUnconfirmed() async throws {
        let pipe = PrivacyPipe()
        let coordinator = pipe.coordinator()
        #expect(await settingsLinkWait { pipe.lastID(named: Link.snapshot) != nil })
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: true))
        #expect(await settingsLinkWait { coordinator.canEdit })

        #expect(coordinator.end())
        #expect(await settingsLinkWait { pipe.edits.count == 1 })
        try pipe.fail(Link.edit)
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        #expect(coordinator.unconfirmed.map(\.target) == [.endAccess] && coordinator.hasAnyUnconfirmed)

        coordinator.refresh()
        #expect(await settingsLinkWait { pipe.requestNames.count == 3 })
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: true))
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        #expect(pipe.requestNames == [Link.snapshot, Link.edit, Link.snapshot])
        #expect(coordinator.unconfirmed.map(\.target) == [.endAccess])
    }
}
