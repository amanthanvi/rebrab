//
//  PrivacyApprovalCoordinatorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@testable import Thaw

@MainActor
@Suite("Detached Privacy approvals", .scratchDefaults)
struct PrivacyApprovalCoordinatorTests {
    private typealias Link = ApprovalsSettingsLink
    private let bundleID = "com.example.privacy"

    @MainActor
    private final class Pipe {
        var sent: [SettingsLinkMessage] = []
        var rows: [Link.SnapshotRow] = []
        lazy var remote = SettingsRemote { [weak self] in self?.sent.append($0) }

        func reply(to name: String, with response: some Encodable) throws {
            let id = try #require(requestID(named: name))
            remote.answered(id: id, payload: SettingsLinkPayload.encode(response), failure: nil)
        }

        func requestID(named name: String) -> UUID? {
            for message in sent.reversed() {
                if case let .request(id, requestName, _) = message, requestName == name { return id }
            }
            return nil
        }
    }

    private final nonisolated class SwitchWriteStore: UserDefaults {
        let switchWrites = Mutex(0)

        override func set(_ value: Any?, forKey key: String) {
            if key == Defaults.Key.settingsURIEnabled.rawValue { switchWrites.withLock { $0 += 1 } }
            super.set(value, forKey: key)
        }
    }

    private var initial: Link.Snapshot { .init(rows: [.init(bundleID: bundleID, pin: .team("TEAMA00001"))], isEnabled: true) }

    private func open(using pipe: Pipe, patience: Duration = .seconds(30), snapshot: Link.Snapshot? = nil) async throws -> PrivacyApprovalsCoordinator {
        let coordinator = PrivacyApprovalsCoordinator(
            isDetached: true,
            patience: patience,
            remote: { pipe.remote },
            install: { pipe.rows = $0.rows }
        )
        coordinator.paneDidAppear()
        #expect(pipe.sent.isEmpty && coordinator.phase == .idle && !coordinator.canEdit)
        coordinator.sessionDidStart()
        #expect(coordinator.phase == .loading && !coordinator.canEdit && !coordinator.canRefresh)
        #expect(await settingsLinkWait { pipe.requestID(named: Link.snapshot) != nil })
        try pipe.reply(to: Link.snapshot, with: snapshot ?? initial)
        #expect(await settingsLinkWait { coordinator.canEdit })
        return coordinator
    }

    @Test("The detached child shows its last app snapshot until the app confirms the edit")
    func detachedPrivacyEditWaitsForReply() async throws {
        let pipe = Pipe()
        SettingsURIHandler.addToWhitelist(bundleId: bundleID, teamIdentifier: "TEAMA00001")
        let coordinator = try await open(using: pipe)
        let grants = SettingsURIDeputyGrants()

        #expect(coordinator.submit(.remove(bundleID: bundleID)))
        #expect(!coordinator.canEdit && !coordinator.canRefresh)
        #expect(await settingsLinkWait { pipe.requestID(named: Link.edit) != nil })
        #expect(pipe.rows == initial.rows)
        #expect(SettingsURIHandler.getWhitelist() == [bundleID])
        #expect(grants.epoch == 0)

        let result = try Link.commit(.remove(bundleID: bundleID), deputyGrants: grants)
        #expect(pipe.rows == initial.rows)
        #expect(SettingsURIHandler.getWhitelist().isEmpty)
        #expect(grants.epoch == 1)

        let request = try #require(pipe.requestID(named: Link.edit))
        pipe.remote.answered(id: request, payload: result, failure: nil)
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.rows.isEmpty)
    }

    @Test("Read-only refresh never resolves an unconfirmed removal", arguments: [false, true])
    func lostReplyRefreshDoesNotReplayEdit(appCommitted: Bool) async throws {
        let pipe = Pipe()
        SettingsURIHandler.addToWhitelist(bundleId: bundleID, teamIdentifier: "TEAMA00001")
        let coordinator = try await open(using: pipe, patience: .milliseconds(500))
        let grants = SettingsURIDeputyGrants()
        let sender = SettingsURISender(bundleIdentifier: bundleID, teamIdentifier: "TEAMA00001", codeHash: nil)
        grants.give(sender, .read)

        #expect(coordinator.submit(.remove(bundleID: bundleID)))
        #expect(await settingsLinkWait { pipe.requestID(named: Link.edit) != nil })
        if appCommitted {
            _ = try Link.commit(.remove(bundleID: bundleID), deputyGrants: grants)
            grants.give(sender, .read)
        } else {
            SettingsURIHandler.removeFromWhitelist(bundleId: bundleID)
        }
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        #expect(coordinator.unconfirmed.map(\.bundleID) == [bundleID])
        #expect(!coordinator.canEdit)
        let before = grants.epoch

        coordinator.refresh()
        #expect(coordinator.phase == .refreshing && !coordinator.canEdit && !coordinator.canRefresh)
        #expect(await settingsLinkWait { pipe.sent.count == 3 })
        try pipe.reply(to: Link.snapshot, with: Link.appSnapshot())
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.rows.isEmpty)
        #expect(coordinator.unconfirmed.map(\.bundleID) == [bundleID])
        #expect(grants.allows(sender, .read) && grants.epoch == before)
        #expect(pipe.sent.count == 3, "refresh sends a snapshot request only")
        coordinator.reload()
        #expect(coordinator.phase == .refreshing)
        try #require(await settingsLinkWait { pipe.sent.count == 4 })
        try pipe.reply(to: Link.snapshot, with: Link.appSnapshot())
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(coordinator.unconfirmed.map(\.bundleID) == [bundleID])
        #expect(grants.allows(sender, .read) && grants.epoch == before)

        if !appCommitted {
            #expect(coordinator.submit(.remove(bundleID: bundleID)))
            #expect(await settingsLinkWait { pipe.sent.count == 5 })
            let request = try #require(pipe.requestID(named: Link.edit))
            let result = try Link.commit(.remove(bundleID: bundleID), deputyGrants: grants)
            pipe.remote.answered(id: request, payload: result, failure: nil)
            #expect(await settingsLinkWait { coordinator.canEdit })
            #expect(coordinator.unconfirmed.isEmpty)
            #expect(!grants.allows(sender, .read) && grants.epoch == before + 1)
        }
    }

    @Test("A Remove again that the app refuses as notListed settles the row and reads the list again (#416)")
    func notListedSettlesTheRow() async throws {
        let pipe = Pipe()
        let other = "com.example.privacy.other"
        SettingsURIHandler.addToWhitelist(bundleId: bundleID, teamIdentifier: "TEAMA00001")
        SettingsURIHandler.addToWhitelist(bundleId: other, teamIdentifier: "TEAMA00001")
        let coordinator = try await open(using: pipe, patience: .milliseconds(500), snapshot: Link.appSnapshot())
        let grants = SettingsURIDeputyGrants()

        // The app commits the Remove; its reply is lost.
        #expect(coordinator.submit(.remove(bundleID: bundleID)))
        #expect(await settingsLinkWait { pipe.requestID(named: Link.edit) != nil })
        _ = try Link.commit(.remove(bundleID: bundleID), deputyGrants: grants)
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        coordinator.refresh()
        #expect(await settingsLinkWait { pipe.sent.count == 3 })
        try pipe.reply(to: Link.snapshot, with: Link.appSnapshot())
        #expect(await settingsLinkWait { coordinator.canEdit })
        // A second Remove, of another row, is lost before it reaches the app: it stays unconfirmed.
        #expect(coordinator.submit(.remove(bundleID: other)))
        #expect(await settingsLinkWait { pipe.sent.count == 4 })
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        #expect(coordinator.unconfirmed.map(\.bundleID) == [bundleID, other])
        coordinator.refresh()
        #expect(await settingsLinkWait { pipe.sent.count == 5 })
        try pipe.reply(to: Link.snapshot, with: Link.appSnapshot())
        #expect(await settingsLinkWait { coordinator.canEdit })

        // Remove again: nothing of the app is left, so the app refuses it.
        #expect(coordinator.submit(.remove(bundleID: bundleID)))
        #expect(await settingsLinkWait { pipe.sent.count == 6 })
        #expect(throws: Link.EditError.notListed) { try Link.commit(.remove(bundleID: bundleID), deputyGrants: grants) }
        try pipe.reply(to: Link.edit, with: Link.Outcome.refused(.notListed))
        #expect(await settingsLinkWait { pipe.sent.count == 7 }, "the list is read again")
        #expect(coordinator.unconfirmed.map(\.bundleID) == [other], "the refusal settles that row only")
        #expect(coordinator.errorMessage == Link.EditError.notListed.localizedDescription)
        try pipe.reply(to: Link.snapshot, with: Link.appSnapshot())
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.rows.map(\.bundleID) == [other])
    }

    @Test("An earlier snapshot reply cannot overwrite the result of a replacement")
    func approvalCoordinatorRejectsSupersededReplies() async throws {
        let pipe = Pipe()
        let coordinator = PrivacyApprovalsCoordinator(isDetached: true, remote: { pipe.remote }, install: { pipe.rows = $0.rows })
        coordinator.paneDidAppear()
        coordinator.sessionDidStart()
        #expect(await settingsLinkWait { pipe.sent.count == 1 })
        let first = try #require(pipe.requestID(named: Link.snapshot))
        let firstRevision = coordinator.activeRequestRevision
        #expect(coordinator.ownsRequest(firstRevision))

        // Make the old continuation ready before cancellation can retire its UUID.
        pipe.remote.answered(id: first, payload: SettingsLinkPayload.encode(initial), failure: nil)
        coordinator.paneDidDisappear()
        coordinator.paneDidAppear()
        #expect(!coordinator.ownsRequest(firstRevision))
        #expect(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 2 })
        #expect(coordinator.phase == .loading && !coordinator.canEdit && !coordinator.canRefresh)
        #expect(pipe.rows.isEmpty)
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: true))
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.rows.isEmpty)
    }

    @Test("An eligible refresh cancelled on navigation runs again when Privacy returns")
    func approvalRefreshSurvivesNavigation() async throws {
        let pipe = Pipe()
        let coordinator = try await open(using: pipe)
        coordinator.reload()
        #expect(coordinator.phase == .refreshing && !coordinator.canRefresh)
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 2 })
        let obsolete = try #require(pipe.requestID(named: Link.snapshot))
        coordinator.paneDidDisappear()
        #expect(!coordinator.canEdit)
        coordinator.paneDidAppear()
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 3 })
        #expect(!coordinator.canEdit && !coordinator.canRefresh)
        pipe.remote.answered(id: obsolete, payload: SettingsLinkPayload.encode(initial), failure: nil)
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: true))
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.rows.isEmpty)
        #expect(pipe.sent.count == 3)
    }

    @Test("A settings notice next to a snapshot reply queues one further refresh", arguments: [false, true])
    func approvalRefreshSurvivesNoticeInReplyBatch(replyFirst: Bool) async throws {
        let pipe = Pipe()
        let coordinator = try await open(using: pipe)
        let inbound = Foundation.Pipe()
        let outbound = Foundation.Pipe()
        var notices = 0
        let session = SettingsProcessSession(navigationState: AppNavigationState(), side: .init(
            reloadSettings: {
                notices += 1
                #expect(coordinator.phase == .refreshing)
            },
            showSettings: {}, terminate: {}, isSettingsShown: { false },
            features: [.init(reload: coordinator.reload)], answered: pipe.remote.answered
        ))
        let writer = inbound.fileHandleForWriting
        defer { try? writer.close() }
        session.start(input: inbound.fileHandleForReading, output: outbound.fileHandleForWriting, onClose: {})
        coordinator.refresh()
        #expect(coordinator.phase == .refreshing && !coordinator.canRefresh)
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 2 })
        let first = try #require(pipe.requestID(named: Link.snapshot))
        let reply = SettingsLinkMessage.reply(id: first, payload: SettingsLinkPayload.encode(initial), failure: nil).line
        let notice = SettingsLinkMessage.settingsChanged.line
        try writer.write(contentsOf: replyFirst ? reply + notice + notice : notice + notice + reply)
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 3 })
        #expect(notices == 2 && !coordinator.canEdit && !coordinator.canRefresh)
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: true))
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.rows.isEmpty && pipe.sent.count == 3)
        withExtendedLifetime(session) {}
    }

    nonisolated enum NoticePhase: CaseIterable, Sendable {
        case loading, editingCommitted, editingRefused, editingUnconfirmed
    }

    @Test("An app notice in the same pipe chunk as an initial or edit reply forces a snapshot",
          arguments: NoticePhase.allCases, [false, true])
    func approvalNoticeSurvivesInitialOrEditReply(phase: NoticePhase, replyFirst: Bool) async throws {
        let pipe = Pipe()
        let coordinator = PrivacyApprovalsCoordinator(isDetached: true, remote: { pipe.remote }, install: { pipe.rows = $0.rows })
        coordinator.paneDidAppear()
        coordinator.sessionDidStart()
        try #require(await settingsLinkWait { pipe.sent.count == 1 })

        let outcome: Link.Outcome
        let expectedPhase: PrivacyApprovalsCoordinator.Phase
        let name: String
        if phase == .loading {
            outcome = .committed(initial)
            expectedPhase = .loading
            name = Link.snapshot
        } else {
            try pipe.reply(to: Link.snapshot, with: initial)
            try #require(await settingsLinkWait { coordinator.canEdit })
            try #require(coordinator.submit(.remove(bundleID: bundleID)))
            try #require(await settingsLinkWait { pipe.sent.count == 2 })
            outcome = switch phase {
            case .loading, .editingCommitted: .committed(.init(rows: [], isEnabled: true))
            case .editingRefused: .refused(.invalid)
            case .editingUnconfirmed: .unconfirmed
            }
            expectedPhase = .editing
            name = Link.edit
        }

        let inbound = Foundation.Pipe()
        let outbound = Foundation.Pipe()
        var notices = 0
        let session = SettingsProcessSession(navigationState: AppNavigationState(), side: .init(
            reloadSettings: {
                notices += 1
                #expect(coordinator.phase == expectedPhase)
            },
            showSettings: {}, terminate: {}, isSettingsShown: { false },
            features: [.init(reload: coordinator.reload)], answered: pipe.remote.answered
        ))
        let writer = inbound.fileHandleForWriting
        defer { try? writer.close() }
        session.start(input: inbound.fileHandleForReading, output: outbound.fileHandleForWriting, onClose: {})
        let request = try #require(pipe.requestID(named: name))
        let payload = phase == .loading ? SettingsLinkPayload.encode(initial) : SettingsLinkPayload.encode(outcome)
        let reply = SettingsLinkMessage.reply(id: request, payload: payload, failure: nil).line
        let notice = SettingsLinkMessage.settingsChanged.line
        let nextCount = pipe.sent.count + 1
        try writer.write(contentsOf: replyFirst ? reply + notice + notice : notice + notice + reply)
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == nextCount })
        #expect(notices == 2 && !coordinator.canEdit && !coordinator.canRefresh)
        let expectedError = phase == .editingRefused ? Link.EditError.invalid.localizedDescription : nil
        #expect(coordinator.errorMessage == expectedError)
        #expect(!coordinator.submit(.remove(bundleID: bundleID)))
        let snapshot = try #require(pipe.requestID(named: Link.snapshot))
        #expect(snapshot != request)
        try pipe.reply(to: Link.snapshot, with: initial)
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.rows == initial.rows && pipe.sent.count == nextCount)
        #expect(coordinator.unconfirmed.count == (phase == .editingUnconfirmed ? 1 : 0))
        #expect(coordinator.errorMessage == expectedError)
        withExtendedLifetime(session) {}
    }

    @Test("A failed initial load consumes only genuinely pending notices")
    func approvalNoticeSurvivesFailedInitialLoad() async throws {
        let pipe = Pipe()
        let coordinator = PrivacyApprovalsCoordinator(isDetached: true, remote: { pipe.remote }, install: { pipe.rows = $0.rows })
        coordinator.paneDidAppear()
        coordinator.sessionDidStart()
        try #require(await settingsLinkWait { pipe.sent.count == 1 })

        for expectedCount in 2...3 {
            let request = try #require(pipe.requestID(named: Link.snapshot))
            if expectedCount == 2 { coordinator.reload() }
            pipe.remote.answered(id: request, payload: nil, failure: "fixture error")
            if expectedCount == 3 {
                try #require(await settingsLinkWait { coordinator.phase == .idle })
                #expect(pipe.sent.count == 2 && !coordinator.canEdit && coordinator.canRefresh)
                coordinator.reload()
            }
            try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == expectedCount })
            #expect(!coordinator.canEdit && !coordinator.canRefresh)
        }
        try pipe.reply(to: Link.snapshot, with: initial)
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.rows == initial.rows && pipe.sent.count == 3)
    }

    @Test("A hidden pane keeps a notice dirty until it can reconcile")
    func approvalNoticeSurvivesHiddenPane() async throws {
        let pipe = Pipe()
        let coordinator = try await open(using: pipe)
        coordinator.paneDidDisappear()
        coordinator.reload()
        #expect(coordinator.phase == .idle && !coordinator.canEdit && !coordinator.canRefresh)
        coordinator.refresh()
        #expect(pipe.sent.count == 1 && coordinator.phase == .idle)
        coordinator.paneDidAppear()
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 2 })
        try pipe.reply(to: Link.snapshot, with: initial)
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(pipe.sent.count == 2)
    }

    @Test("A newer notice survives a failed snapshot without retrying indefinitely")
    func failedApprovalRefreshStillHandlesNewerNotice() async throws {
        let pipe = Pipe()
        let coordinator = try await open(using: pipe)
        coordinator.refresh()
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 2 })
        let first = try #require(pipe.requestID(named: Link.snapshot))
        coordinator.reload()
        pipe.remote.answered(id: first, payload: nil, failure: "fixture error")

        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 3 })
        let second = try #require(pipe.requestID(named: Link.snapshot))
        pipe.remote.answered(id: second, payload: nil, failure: "fixture error")
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        #expect(pipe.sent.count == 3 && !coordinator.canEdit && coordinator.canRefresh)
    }

    @Test("A typed refusal lets the user try another edit, and an unreadable reply requires refresh")
    func approvalCoordinatorDistinguishesRefusalFromUnconfirmed() async throws {
        let pipe = Pipe()
        let coordinator = try await open(using: pipe)
        let edit = Link.Edit.remove(bundleID: bundleID)
        #expect(coordinator.submit(edit))
        #expect(await settingsLinkWait { pipe.sent.count == 2 })
        try pipe.reply(to: Link.edit, with: Link.Outcome.refused(.invalid))
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(coordinator.errorMessage == Link.EditError.invalid.localizedDescription)
        #expect(coordinator.unconfirmed.isEmpty)

        #expect(coordinator.submit(edit))
        #expect(await settingsLinkWait { pipe.sent.count == 3 })
        let second = try #require(pipe.requestID(named: Link.edit))
        pipe.remote.answered(id: second, payload: Data(), failure: nil)
        #expect(await settingsLinkWait { coordinator.phase == .idle })
        #expect(!coordinator.canEdit && coordinator.canRefresh)
        #expect(coordinator.unconfirmed == [.init(edit)])
        #expect(pipe.rows == initial.rows)
    }

    @Test("Detached approval rows ignore local membership and pin changes")
    func detachedRowsUseOnlyAppSnapshots() async throws {
        let pipe = Pipe()
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.local", codeHash: "aa")
        let model = PrivacySettings(isDetached: true, remote: { pipe.remote })
        #expect(model.whitelistedApps.isEmpty)
        model.approvalEdits.paneDidAppear()
        model.approvalEdits.sessionDidStart()
        #expect(await settingsLinkWait { pipe.requestID(named: Link.snapshot) != nil })
        try pipe.reply(to: Link.snapshot, with: initial)
        #expect(await settingsLinkWait { model.approvalEdits.canEdit })
        #expect(model.whitelistedApps.map(\.bundleId) == [bundleID])

        SettingsURIHandler.addToWhitelist(bundleId: bundleID, codeHash: "bb")
        SettingsURIHandler.settingsChangeNotificationCenter.post(name: .settingsURIWhitelistDidChange, object: nil)
        model.refreshWhitelist()
        #expect(model.whitelistedApps.first?.pin == .team("TEAMA00001"))
        let feature = Link.child(model)
        feature.reload()
        #expect(await settingsLinkWait { pipe.sent.count == 2 })
        try pipe.reply(to: Link.snapshot, with: initial)
        #expect(await settingsLinkWait { model.approvalEdits.canEdit })
        #expect(model.whitelistedApps.first?.pin == .team("TEAMA00001"))
    }

    @Test("A detached Privacy switch neither reads nor writes the stored value: only an app snapshot sets it (#414)")
    func detachedSwitchReloadDoesNotWriteDefaults() throws {
        let name = ScratchDefaults.name("PrivacySwitch")
        let store = try #require(SwitchWriteStore(suiteName: name))
        let previous = Defaults.store
        Defaults.store = store
        defer {
            Defaults.store = previous
            ScratchDefaults.remove(name)
        }
        Defaults.set(false, forKey: .settingsURIEnabled)
        let model = PrivacySettings(isDetached: true)
        Defaults.set(true, forKey: .settingsURIEnabled)
        let writesBeforeReload = store.switchWrites.withLock { $0 }
        model.loadInitialState()
        #expect(!model.hasSwitchProjection && !model.isSettingsURIEnabled, "no switch value before the app reports one")
        #expect(store.switchWrites.withLock { $0 } == writesBeforeReload)
        model.loadInitialState()
        #expect(store.switchWrites.withLock { $0 } == writesBeforeReload)
    }

    @Test("Detached Settings removes an oversized legacy row using a bounded request")
    func detachedRemovalOfOversizedLegacyRowUsesBoundedRequest() async throws {
        let pipe = Pipe()
        let identifier = String(repeating: "a", count: Link.maxRequestBytes + 1)
        Defaults.set([identifier], forKey: .settingsURIWhitelist)
        try Defaults.set(JSONEncoder().encode([identifier: "TEAMA00001"]), forKey: .settingsURISigningIdentities)
        let coordinator = try await open(using: pipe, snapshot: Link.appSnapshot())
        #expect(pipe.rows.first?.bundleID.utf8.count == identifier.utf8.count)
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let handler = try #require(Link.app(gate: gate, deputyGrants: grants).immediateRequests[Link.edit])

        #expect(coordinator.submit(.remove(bundleID: identifier)))
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 2 })
        guard case let .request(id, _, payload) = pipe.sent[1] else {
            Issue.record("Expected the removal request")
            return
        }
        #expect(payload.count <= Link.maxRequestBytes)
        let reply = try handler(payload)
        pipe.remote.answered(id: id, payload: reply, failure: nil)
        #expect(await settingsLinkWait { coordinator.canEdit })
        #expect(grants.epoch == 1 && pipe.rows.isEmpty && coordinator.unconfirmed.isEmpty)
        #expect(Link.StoredApprovals.read() == .init(members: [], teams: [:], hashes: [:]))
        let missing = try handler(payload)
        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: missing) == .refused(.invalid))
        #expect(grants.epoch == 1)
    }

    @Test("Equivalent approval spellings have distinct rows, installed checks and retry targets")
    func paneApprovalsHaveLiteralRowIdentity() async throws {
        let compact = "com.example.caf\u{E9}"
        let decomposed = "com.example.cafe\u{301}"
        let snapshot = Link.Snapshot(rows: [compact, decomposed].map {
            .init(bundleID: $0, pin: .team("TEAMA00001"))
        }, isEnabled: true)
        let pipe = Pipe()
        let model = PrivacySettings(isDetached: true, remote: { pipe.remote })
        let coordinator = model.approvalEdits
        model.installedLookup = .init(
            locate: { id in id.utf8.elementsEqual(compact.utf8) ? URL(fileURLWithPath: "/Applications/Fixture.app") : nil },
            identify: { _ in SettingsURISender(bundleIdentifier: compact, teamIdentifier: "TEAMA00001", codeHash: nil) }
        )
        coordinator.paneDidAppear()
        coordinator.sessionDidStart()
        try #require(await settingsLinkWait { pipe.sent.count == 1 })
        try pipe.reply(to: Link.snapshot, with: snapshot)
        try #require(await settingsLinkWait { coordinator.canEdit })
        await model.installedCheck?.value

        let compactID = Data(compact.utf8)
        let decomposedID = Data(decomposed.utf8)
        let rows = model.whitelistedApps
        #expect(compact == decomposed && compactID != decomposedID)
        #expect(Set(rows.map(\.id)) == [compactID, decomposedID])
        #expect(rows.first { $0.id == compactID }?.installed == .matches)
        #expect(rows.first { $0.id == decomposedID }?.installed == .notInstalled)
        // Equal pins and installed state still leave the two literal rows distinct.
        model.applyInstalledChecks([(compact, .notInstalled)], revision: model.adoptedSnapshotRevision)
        #expect(model.whitelistedApps[0] != model.whitelistedApps[1])

        for (index, id) in [compact, decomposed].enumerated() {
            try #require(coordinator.submit(.remove(bundleID: id)))
            try #require(await settingsLinkWait { pipe.sent.count == 2 + index * 2 })
            try pipe.reply(to: Link.edit, with: Link.Outcome.unconfirmed)
            try #require(await settingsLinkWait { coordinator.phase == .idle })
            coordinator.refresh()
            try #require(await settingsLinkWait { pipe.sent.count == 3 + index * 2 })
            try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [snapshot.rows[1]], isEnabled: true))
            try #require(await settingsLinkWait { coordinator.canEdit })
        }
        #expect(coordinator.unconfirmed.map(\.target) == [.row(compactID), .row(decomposedID)])
        #expect(!model.hasApproval(compactID) && model.hasApproval(decomposedID))

        try #require(coordinator.submit(.remove(bundleID: compact)))
        try #require(await settingsLinkWait { pipe.sent.count == 6 })
        try pipe.reply(to: Link.edit, with: Link.Outcome.committed(.init(rows: [snapshot.rows[1]], isEnabled: true)))
        try #require(await settingsLinkWait { coordinator.canEdit })
        #expect(coordinator.unconfirmed.map(\.target) == [.row(decomposedID)])
    }

    @Test("Installed-app checks use the adopted pin and cannot publish results for an older snapshot")
    func stalePinCheckCannotReplaceAcknowledgedRows() async throws {
        let pipe = Pipe()
        let model = PrivacySettings(isDetached: true, remote: { pipe.remote })
        let firstLookupEntered = Mutex(false)
        let releaseOldLookup = DispatchSemaphore(value: 0)
        let hash = String(repeating: "aa", count: 20)
        defer { releaseOldLookup.signal() }

        SettingsURIHandler.addToWhitelist(bundleId: bundleID, codeHash: String(repeating: "bb", count: 20))
        model.installedLookup = .init(
            locate: { _ in URL(fileURLWithPath: "/Applications/Fixture.app") },
            identify: { [bundleID] _ in
                let first = firstLookupEntered.withLock {
                    let wasEntered = $0
                    $0 = true
                    return !wasEntered
                }
                if first {
                    _ = releaseOldLookup.wait(timeout: .now() + .seconds(10))
                    return SettingsURISender(bundleIdentifier: bundleID, teamIdentifier: "TEAMA00001", codeHash: nil)
                }
                return SettingsURISender(bundleIdentifier: bundleID, teamIdentifier: nil, codeHash: hash)
            }
        )

        model.approvalEdits.paneDidAppear()
        model.approvalEdits.sessionDidStart()
        #expect(await settingsLinkWait { pipe.sent.count == 1 })
        try pipe.reply(to: Link.snapshot, with: initial)
        #expect(await settingsLinkWait { firstLookupEntered.withLock { $0 } })
        let obsolete = model.installedCheck
        let obsoleteRevision = model.adoptedSnapshotRevision

        model.approvalEdits.refresh()
        #expect(await settingsLinkWait { pipe.sent.count == 2 })
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [.init(bundleID: bundleID, pin: .codeHash(hash))], isEnabled: true))
        #expect(await settingsLinkWait { model.whitelistedApps.first?.installed == .matches })
        #expect(obsolete?.isCancelled == true)
        releaseOldLookup.signal()
        await obsolete?.value
        // Exercise the publishing seam independently of cancelling the old task.
        model.applyInstalledChecks([(bundleID, .differs)], revision: obsoleteRevision)

        #expect(model.whitelistedApps.first?.pin == .codeHash(hash))
        #expect(model.whitelistedApps.first?.installed == .matches)
        let row = try #require(model.whitelistedApps.first)
        var different = row
        different.installed = .differs
        #expect(row != different)
        different = row
        different.pin = .none
        #expect(row != different)
    }

    @Test("Cancelling an installed-app check prevents publication at the current revision")
    func cancelledPinCheckCannotPublishAtCurrentRevision() async throws {
        let pipe = Pipe()
        let model = PrivacySettings(isDetached: true, remote: { pipe.remote })
        let lookupEntered = Mutex(false)
        let releaseLookup = DispatchSemaphore(value: 0)
        defer { releaseLookup.signal() }
        model.installedLookup = .init(
            locate: { _ in URL(fileURLWithPath: "/Applications/Fixture.app") },
            identify: { [bundleID] _ in
                lookupEntered.withLock { $0 = true }
                _ = releaseLookup.wait(timeout: .now() + .seconds(5))
                return SettingsURISender(bundleIdentifier: bundleID, teamIdentifier: "TEAMA00001", codeHash: nil)
            }
        )
        model.approvalEdits.paneDidAppear()
        model.approvalEdits.sessionDidStart()
        try #require(await settingsLinkWait(timeout: .seconds(2)) { pipe.sent.count == 1 })
        try pipe.reply(to: Link.snapshot, with: initial)
        try #require(await settingsLinkWait(timeout: .seconds(2)) { lookupEntered.withLock { $0 } })
        let check = try #require(model.installedCheck)
        let revision = model.adoptedSnapshotRevision
        check.cancel()
        releaseLookup.signal()
        await check.value
        #expect(model.adoptedSnapshotRevision == revision)
        #expect(model.whitelistedApps.first?.installed == .checking)
    }

    @Test("Detached Settings without a remote remains unavailable")
    func detachedPrivacyWithoutRemoteNeverWritesLocally() async {
        SettingsURIHandler.addToWhitelist(bundleId: bundleID, teamIdentifier: "TEAMA00001")
        let model = PrivacySettings(isDetached: true, remote: { nil })
        model.approvalEdits.paneDidAppear()
        model.approvalEdits.sessionDidStart()
        #expect(await settingsLinkWait { model.approvalEdits.unavailable })
        model.removeFromWhitelist(bundleId: bundleID)
        #expect(!model.approvalEdits.canEdit)
        #expect(model.whitelistedApps.isEmpty)
        #expect(SettingsURIHandler.getWhitelist() == [bundleID])
    }
}
