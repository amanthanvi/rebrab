//
//  PrivacyFollowupFixtures.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Scratch stores and requests for the Privacy follow-up suites (#414, #415). Each test makes its own stores, so nothing
/// it revokes or fences reaches another test or the app's shared ones.
@MainActor
struct PrivacyStores {
    typealias Link = ApprovalsSettingsLink

    let clock = SettingsURIApprovalGateTests.Clock()
    let gate: SettingsURIApprovalGate
    let grants = SettingsURIDeputyGrants()
    let consent = SettingsURIOrdinaryConsent()
    let transactions = PrivacyTransactions()

    /// session is the login session the gate takes as Rebrab's: the console's by default, Rebrab's own for a test that
    /// also asks through the intents' dialog, whose gate sender carries it.
    init(session: UInt32? = SettingsURIApprovalGateTests.consoleSession) {
        gate = SettingsURIApprovalGateTests.gate(clock, session: session)
    }

    /// An approvals context on these stores, writing to the scratch defaults through write.
    func context(
        write: @escaping @MainActor (Any, Defaults.Key) throws -> Void = { Defaults.set($0, forKey: $1) },
        read: @escaping @MainActor () -> Link.StoredApprovals = { Link.StoredApprovals.read() },
        isEnabled: @escaping @MainActor () -> Bool = { SettingsURIHandler.isEnabled() },
        publish: @escaping @MainActor () -> Void = { Link.notifyListChanged() }
    ) -> Link.Context {
        // No registrations unless a test gives its own (#416): nothing the app's holds or reporter keep is touched.
        Link.Context(
            gate: gate, deputyGrants: grants, consent: consent, transactions: transactions,
            read: read, isEnabled: isEnabled, write: write, publish: publish,
            registrations: PrivacyRegistrations(items: { nil }, section: { nil }, spaces: { nil })
        )
    }

    /// What admission's default dialogs are bound to here, with dialog standing in for the OS dialog only.
    func consentContext(
        isEnabled: @escaping @MainActor () -> Bool = { SettingsURIHandler.isEnabled() },
        write: @escaping @MainActor (Any, Defaults.Key) -> Void = { Defaults.set($0, forKey: $1) },
        dialog: @escaping SettingsURIHandler.DialogRunner
    ) -> SettingsURIHandler.ConsentContext {
        SettingsURIHandler.ConsentContext(gate: gate, ordinary: consent, isEnabled: isEnabled, write: write, dialog: dialog)
    }

    /// Runs change through the app transaction on these stores and decodes what it answered.
    @discardableResult
    func commit(_ change: Link.Edit, context: Link.Context? = nil) throws -> Link.Outcome? {
        let data = try Link.commit(change, context: context ?? self.context())
        return SettingsLinkPayload.decode(Link.Outcome.self, from: data)
    }

    /// A refusal and a cooldown for sender, as the person's Deny leaves them.
    func recordDeny(for sender: SettingsURISender) {
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender)
    }
}

@MainActor
enum PrivacyRequests {
    static let own = "com.amanthanvi.rebrab"

    static func query(identifier: String? = nil, callback: String? = nil) -> SettingsURILauncherQuery {
        SettingsURILauncherQuery(identifier: identifier, callback: callback, broadcast: false, requestId: nil, move: nil)
    }

    static let listItems = SettingsURIRequest(route: .launcher(.listItems, query(callback: "launcher://list")))
    static let activate = SettingsURIRequest(route: .launcher(.activateItem, query(identifier: "com.example.x:Item-0")))
    static let proxyPress = SettingsURIRequest(route: .proxyPress(bundle: "com.example.x"))
    static let dump = SettingsURIRequest(route: .dumpItems(callback: nil))
    static let deputyRoutes = [listItems, activate, proxyPress, dump]

    static let authorize = SettingsURIRequest(route: .authorize)
    static let itemHold = SettingsURIRequest(route: .revealItem(bundle: "com.example.x", itemID: nil, hold: true))
    static let sectionHold = SettingsURIRequest(route: .revealSection(hold: true))
    static let watchSpaces = SettingsURIRequest(route: .watchSpaces)
    static let plainReveal = SettingsURIRequest(route: .revealSection(hold: false))
    static let registering = [itemHold, sectionHold, watchSpaces]

    static func sender(_ name: String, team: String? = nil, hash: String? = "aa") -> SettingsURISender {
        SettingsURIApprovalGateTests.sender(name, team: team, hash: hash)
    }

    static func stranger(_ tag: String = "stranger") -> SettingsURISender {
        sender("com.example.\(tag).\(UUID().uuidString)")
    }

    /// Admits request from identity through the app's dispatch handoff, with consent's dialog the only stand-in, and
    /// counts the routes handed off.
    static func admitAndDispatch(
        _ request: SettingsURIRequest,
        _ identity: SettingsURISender,
        stores: PrivacyStores,
        consent: SettingsURIHandler.ConsentContext,
        isZenModeActive: @escaping () -> Bool = { false },
        dispatched: inout Int
    ) -> SettingsURIHandler.RouteAdmission {
        var count = 0
        let admission = SettingsURIHandler.admitAndDispatch(
            request, identity: identity, builtInTrust: { _ in false }, isZenModeActive: isZenModeActive, consent: consent
        ) {
            SettingsURIHandler.admit(
                forDispatch: request, identity: identity, builtInTrust: { _ in false }, ownBundleID: own,
                isZenModeActive: isZenModeActive, deputyGrants: stores.grants, consent: $0
            )
        } dispatch: { _ in
            count += 1
        }
        dispatched += count
        return admission
    }
}

extension SettingsURIHandler.RouteAdmission {
    var stopCode: SettingsURIHandler.StopCode? {
        if case let .stop(_, code) = self { return code }
        return nil
    }

    var runs: Bool {
        if case .run = self { return true }
        return false
    }
}

/// The Troubleshooting task runner and its link with every step but Reset a no-op, recording what the app answers.
@MainActor
final class ToolsResetHarness {
    var resets = 0
    var reset: () throws -> Void
    var sent: [ToolsTaskAnswer] = []
    let tools = ToolsSettings()
    let moveMonitor = MovePipelineMonitor()
    /// The gate the link screens moves by.
    var gate: RevealGate?

    init(reset: @escaping () throws -> Void) {
        self.reset = reset
        tools.setLogEnabled = { _ in }
        tools.sendRotationPolicy = { _ in }
    }

    var performer: ToolsTaskPerformer {
        ToolsTaskPerformer(
            waitForMoves: {},
            resetSettings: { [self] in
                resets += 1
                try reset()
                return .done
            },
            rebuildSavedLayout: { LayoutBackups.Outcome(keysWritten: 0, sectionsChanged: 0, absent: 0, backupName: nil) },
            forgetStrandedRepairs: {},
            restartMenuBar: {},
            resetPermissions: { "" },
            chooseReducedMode: {},
            openRecovery: {},
            writeItemList: { URL(fileURLWithPath: "/tmp/unused.json") },
            restoreBackup: { _ in LayoutBackups.Outcome(keysWritten: 0, sectionsChanged: 0, absent: 0, backupName: nil) },
            relaunch: {},
            quit: {}
        )
    }

    lazy var link = ToolsAppLink(tools: tools, moveMonitor: moveMonitor, app: ToolsAppLink.AppSide(
        performer: { [weak self] in self?.performer },
        relaunch: {},
        openLogFile: { nil },
        newestLogFile: { nil },
        sampleDirectory: { FileManager.default.temporaryDirectory },
        isLayoutTableUnreadable: { false },
        revealGate: { [weak self] in self?.gate },
        send: { [weak self] topic, payload in
            guard topic == ToolsLink.answer, let answer = SettingsLinkPayload.decode(ToolsTaskAnswer.self, from: payload) else { return .sent }
            self?.sent.append(answer)
            return .sent
        }
    ))

    /// Sends a Reset as the settings process does, from an origin that is live while isLive says so.
    func requestReset(isLive: @escaping @MainActor () -> Bool) throws -> UUID {
        let request = ToolsTaskRequest(id: UUID(), task: .run(.resetSettings))
        let payload = try #require(SettingsLinkPayload.encode(request))
        link.received(payload, from: SettingsCommandOrigin(isLive: isLive))
        return request.id
    }
}

/// The settings process's end of the link for a detached pane: it records the requests sent and answers them by hand.
@MainActor
final class PrivacyPipe {
    typealias Link = ApprovalsSettingsLink
    var sent: [SettingsLinkMessage] = []
    var rows: [Link.SnapshotRow] = []
    lazy var remote = SettingsRemote { [weak self] in self?.sent.append($0) }

    /// The requests sent so far, by name, in order.
    var requestNames: [String] {
        sent.compactMap { if case let .request(_, name, _) = $0 { name } else { nil } }
    }

    /// The edits sent so far, in order.
    var edits: [Link.Edit] {
        sent.compactMap {
            guard case let .request(_, name, payload) = $0, name == Link.edit else { return nil }
            return SettingsLinkPayload.decode(Link.Edit.self, from: payload)
        }
    }

    func lastID(named name: String) -> UUID? {
        for message in sent.reversed() {
            if case let .request(id, requestName, _) = message, requestName == name { return id }
        }
        return nil
    }

    func reply(to name: String, with response: some Encodable) throws {
        let id = try #require(lastID(named: name))
        remote.answered(id: id, payload: SettingsLinkPayload.encode(response), failure: nil)
    }

    func fail(_ name: String, _ failure: String = "lost") throws {
        let id = try #require(lastID(named: name))
        remote.answered(id: id, payload: nil, failure: failure)
    }

    /// A detached coordinator on this pipe, its pane up and its session started, with the first snapshot asked for.
    func coordinator(installed: @escaping (Link.Snapshot) -> Void = { _ in }) -> PrivacyApprovalsCoordinator {
        let coordinator = PrivacyApprovalsCoordinator(
            isDetached: true, patience: .seconds(30), remote: { [unowned self] in remote }, install: installed
        )
        coordinator.paneDidAppear()
        coordinator.sessionDidStart()
        return coordinator
    }
}

/// A stand-in settings process's end of the pipes, counting the replies it reads.
@MainActor
final class PrivacyPeer {
    let toPeer = Pipe()
    let fromPeer = Pipe()
    private(set) var end: SettingsLinkEndpoint?
    private(set) var replies = 0
    /// The host's end handler for this process, once it has launched.
    private(set) var onEnd: (@Sendable (Int32) -> Void)?

    func connect(onEnd: (@Sendable (Int32) -> Void)? = nil) {
        self.onEnd = onEnd
        end = SettingsLinkEndpoint(input: toPeer.fileHandleForReading, output: fromPeer.fileHandleForWriting) { [weak self] message in
            if case .reply = message { self?.replies += 1 }
        }
    }

    func close() {
        end?.close()
    }
}

/// A host whose launches connect these stand-in settings processes, in order.
@MainActor
func privacyHost(launching peers: [PrivacyPeer], feature: SettingsAppFeature) -> SettingsProcessHost {
    var waiting = peers
    return SettingsProcessHost(
        app: .init(
            reloadSettings: {}, openInApp: { _ in }, pageChanged: { _ in }, quit: {},
            features: [feature]
        ),
        isEnabled: { true },
        launch: { _, onEnd in
            let peer = waiting.removeFirst()
            peer.connect(onEnd: onEnd)
            return .init(
                processIdentifier: -1, isRunning: { true },
                fromChild: peer.fromPeer.fileHandleForReading, toChild: peer.toPeer.fileHandleForWriting
            )
        }
    )
}
