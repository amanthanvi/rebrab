//
//  EndPreemptionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A11: End Menu Bar Access Now needs only the live app and no edit already being sent. It cancels a read in flight,
/// runs in the same request slot, and the read follows once it has settled. A lost End can be sent again at once (#415).
@MainActor
@Suite("End preempts snapshots without requiring fresh rows (A11)", .serialized, .scratchDefaults)
struct EndPreemptionTests {
    typealias Link = ApprovalsSettingsLink

    @Test("End during the first read, with no rows and another edit unconfirmed, is sent at once and followed by one read")
    func endPreemptsSnapshotsWithoutRequiringFreshRows() async throws {
        let pipe = PrivacyPipe()
        var installed: [Link.Snapshot] = []
        let coordinator = pipe.coordinator { installed.append($0) }
        #expect(await settingsLinkWait { pipe.requestNames == [Link.snapshot] })
        let staleRead = try #require(pipe.lastID(named: Link.snapshot))
        #expect(!coordinator.canEdit && coordinator.canEnd)

        #expect(coordinator.end())
        #expect(await settingsLinkWait { pipe.requestNames == [Link.snapshot, Link.edit] })
        #expect(pipe.edits == [.endAccess])
        // The cancelled read's late answer is dropped.
        pipe.remote.answered(id: staleRead, payload: SettingsLinkPayload.encode(Link.Snapshot(rows: [], isEnabled: true)), failure: nil)
        try pipe.reply(to: Link.edit, with: Link.Outcome.committed(.init(rows: [], isEnabled: false)))
        #expect(await settingsLinkWait { pipe.requestNames == [Link.snapshot, Link.edit, Link.snapshot] })
        #expect(installed == [.init(rows: [], isEnabled: false)])
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: false))
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.requestNames.count == 3, "one follow-up read")
    }

    @Test("A lost End can be sent again before any refresh, while another target is unconfirmed")
    func lostEndCanBeSentAgain() async throws {
        let pipe = PrivacyPipe()
        let coordinator = pipe.coordinator()
        #expect(await settingsLinkWait { pipe.lastID(named: Link.snapshot) != nil })
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [.init(bundleID: "com.example.a", pin: nil)], isEnabled: true))
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(coordinator.submit(.remove(bundleID: "com.example.a")))
        #expect(await settingsLinkWait { pipe.edits.count == 1 })
        #expect(!coordinator.canEnd, "End waits for an edit already being sent")
        try pipe.fail(Link.edit)
        #expect(await settingsLinkWait { coordinator.phase == .idle })

        #expect(coordinator.end())
        #expect(await settingsLinkWait { pipe.edits.count == 2 })
        try pipe.fail(Link.edit)
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        #expect(coordinator.unconfirmed.map(\.target) == [.row(Data("com.example.a".utf8)), .endAccess])
        #expect(!coordinator.canEdit && coordinator.canEnd, "End Again before a refresh")
        #expect(coordinator.end())
        #expect(await settingsLinkWait { pipe.edits == [.remove(bundleID: "com.example.a"), .endAccess, .endAccess] })
    }
}
