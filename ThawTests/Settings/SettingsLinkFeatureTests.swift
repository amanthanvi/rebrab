//
//  SettingsLinkFeatureTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Observation
import Testing
@testable import Thaw

/// Live state a page's feature reads, as a page's model would hold it.
@MainActor
@Observable
private final class LiveState {
    var count = 0
}

/// A payload with enough keys that an encoder free to order them would not repeat itself.
private struct ManyKeys: Encodable {
    var alpha = 1
    var bravo = "two"
    var charlie = [3]
    var delta = true
    var echo = 5.0
    var foxtrot = ["six": 6]
    var golf = 7
    var hotel = "eight"
}

/// What a page's features were asked to do, on either side of the link.
@MainActor
private final class FeatureCalls {
    var commands = [String]()
    var reloads = 0
    var storeReads = [String]()
    var statuses = [String]()
    var ends = 0
}

/// The pipes between a host and a stand-in for the settings process, or between a session and a stand-in for the app.
@MainActor
private final class LinkPipes {
    let toPeer = Pipe()
    let fromPeer = Pipe()
    private(set) var received = [SettingsLinkMessage]()
    private(set) var end: SettingsLinkEndpoint?
    /// Hears every message the stand-in reads, for a test that answers or waits on one.
    var onMessage: (SettingsLinkMessage) -> Void = { _ in }

    /// What reached the stand-in, leaving out the notices any defaults write in the test process sends.
    var messages: [SettingsLinkMessage] {
        received.filter { $0 != .settingsChanged }
    }

    var reloadCount: Int { received.count { $0 == .settingsChanged } }

    /// The stand-in's end: it reads what the tested end writes, and writes what the tested end reads.
    func connectPeer(maximumLineBytes: Int = SettingsLinkMessage.maximumLineBytes) {
        end = SettingsLinkEndpoint(
            input: toPeer.fileHandleForReading,
            output: fromPeer.fileHandleForWriting,
            maximumLineBytes: maximumLineBytes,
            onMessage: { [weak self] in
                self?.received.append($0)
                self?.onMessage($0)
            }
        )
    }

    func close() {
        end?.close()
    }
}

/// On a scratch store: its navigation state writes Defaults (the hidden sidebar panes).
@Suite("Settings process link features", .scratchDefaults)
@MainActor
final class SettingsLinkFeatureTests {
    private let calls = FeatureCalls()
    private let live = LiveState()
    private let pipes = LinkPipes()
    /// Ends the stand-in settings process, as the system does when the real one exits.
    private var endProcess: (@Sendable (Int32) -> Void)?

    isolated deinit {
        pipes.close()
    }

    private func appFeature() -> SettingsAppFeature {
        let calls = calls
        let live = live
        return SettingsAppFeature(
            statuses: ["count": { SettingsLinkPayload.encode(live.count / 2) }],
            commands: ["bump": { payload in
                calls.commands.append("bump \(SettingsLinkPayload.decode(Int.self, from: payload) ?? -1)")
            }],
            requests: ["double": { payload in
                guard let number = SettingsLinkPayload.decode(Int.self, from: payload), number >= 0 else {
                    throw CocoaError(.featureUnsupported)
                }
                return SettingsLinkPayload.encode(number * 2) ?? Data()
            }],
            reload: { calls.reloads += 1 },
            stores: ["profiles": { calls.storeReads.append("profiles") }],
            processEnded: { calls.ends += 1 }
        )
    }

    /// A remote whose requests reach the started host through the pipes, and whose replies come back the same way.
    private func linkedRemote(maximumLineBytes: Int = SettingsLinkMessage.maximumLineBytes) -> SettingsRemote {
        let remote = SettingsRemote(maximumLineBytes: maximumLineBytes, writeLine: { [pipes] line in
            pipes.end?.writeLine(line) ?? false
        })
        pipes.onMessage = { message in
            if case let .reply(id, payload, failure) = message {
                remote.answered(id: id, payload: payload, failure: failure)
            }
        }
        return remote
    }

    /// A host whose settings process is the pipes' stand-in.
    private func startedHost(
        extraFeatures: [SettingsAppFeature] = [], connectPeer: Bool = true,
        maximumLineBytes: Int = SettingsLinkMessage.maximumLineBytes, quit: @escaping () -> Void = {}
    ) -> SettingsProcessHost {
        let pipes = pipes
        let host = SettingsProcessHost(
            app: SettingsProcessHost.AppSide(
                reloadSettings: {},
                openInApp: { _ in },
                pageChanged: { _ in },
                quit: quit,
                features: [appFeature()] + extraFeatures
            ),
            isEnabled: { true },
            launch: { [weak self] _, onEnd in
                self?.endProcess = onEnd
                if connectPeer { pipes.connectPeer(maximumLineBytes: maximumLineBytes) }
                return SettingsProcessHost.Child(
                    processIdentifier: -1,
                    isRunning: { true },
                    fromChild: pipes.fromPeer.fileHandleForReading,
                    toChild: pipes.toPeer.fileHandleForWriting
                )
            },
            maximumLineBytes: maximumLineBytes
        )
        #expect(host.show(pane: "General", simpleMode: false))
        return host
    }

    private func counts() -> [Int] {
        pipes.messages.compactMap { message in
            guard case let .status(topic: "count", payload) = message else { return nil }
            return SettingsLinkPayload.decode(Int.self, from: payload)
        }
    }

    @Test("A page's live state is sent when the process starts and when it changes, and not twice the same")
    func statusFollowsLiveState() async {
        let host = startedHost()
        #expect(await settingsLinkWait { counts() == [0] })
        live.count = 1
        live.count = 2
        #expect(await settingsLinkWait { counts() == [0, 1] }, "A change that leaves the payload as it was is not sent")
        host.send(status: "count", payload: Data("7".utf8))
        #expect(await settingsLinkWait { counts() == [0, 1, 7] })
    }

    @Test("The app runs a page's command, reads its store again and reloads after a defaults write")
    func appRunsWhatThePageAsks() async {
        let host = startedHost()
        let remote = SettingsRemote { [pipes] in pipes.end?.send($0) }
        remote.perform("bump", 3)
        remote.perform("nobody runs this")
        remote.saved(store: "profiles")
        remote.saved(store: "another page's store")
        pipes.end?.send(.settingsChanged)
        #expect(await settingsLinkWait { calls.commands == ["bump 3"] && calls.storeReads == ["profiles"] && calls.reloads > 0 })
        host.saved(store: "profiles")
        #expect(await settingsLinkWait { pipes.messages.contains(.storeChanged(store: "profiles")) })
    }

    @Test("A request is answered by the page that owns it, and its error comes back in the app's words")
    func requestIsAnswered() async throws {
        let host = startedHost()
        let remote = linkedRemote()
        let doubled: Int = try await remote.request("double", 21)
        #expect(doubled == 42)
        await #expect(throws: SettingsRequestError.failed(CocoaError(.featureUnsupported).localizedDescription)) {
            let _: Int = try await remote.request("double", -1)
        }
        await #expect(throws: SettingsRequestError.failed("nobody answers this")) {
            let _: Int = try await remote.request("nobody answers this", 1)
        }
        await #expect(throws: SettingsRequestError.unreadable) {
            let _: String = try await remote.request("double", 2)
        }
        #expect(host.isLinked)
    }

    @Test("A request the app never answers gives up, and an answer that comes later is dropped")
    func requestGivesUp() async {
        var sent = [SettingsLinkMessage]()
        let remote = SettingsRemote { sent.append($0) }
        await #expect(throws: SettingsRequestError.noAnswer) {
            let _: Int = try await remote.request("double", 1, patience: .milliseconds(20))
        }
        guard case let .request(id, name, _) = sent.first else {
            Issue.record("The request was not sent")
            return
        }
        #expect(name == "double")
        remote.answered(id: id, payload: Data("2".utf8), failure: nil)
    }

    @Test("An over-budget child frame never reaches the host or waits for a reply")
    func oversizedChildFramesFailBeforeSending() async throws {
        let limit = 512
        var receivedRequests = 0
        let feature = SettingsAppFeature(immediateRequests: ["probe": { _ in
            receivedRequests += 1
            return Data("1".utf8)
        }])
        // The host can accept these bytes, so it would observe them if a child write escaped either guard.
        let host = startedHost(extraFeatures: [feature], connectPeer: false)
        pipes.connectPeer(maximumLineBytes: limit)
        let remote = linkedRemote(maximumLineBytes: limit)
        let large = String(repeating: "a", count: limit)
        await #expect(throws: SettingsRequestError.frameTooLarge) {
            let _: Int = try await remote.request("probe", large, patience: .seconds(2))
        }
        let payload = try #require(SettingsLinkPayload.encode(large))
        let command = SettingsLinkMessage.command(name: "bump", payload: payload)
        remote.perform("bump", large)
        let child = try #require(pipes.end)
        #expect(!child.sendChecked(command))
        #expect(!child.writeLine(command.line))

        let reply: Int = try await remote.request("double", 21)
        #expect(reply == 42 && host.isLinked)
        #expect(receivedRequests == 0 && calls.commands.isEmpty)
    }

    @Test("The host replaces an oversized reply with a small failure for the waiting request", arguments: [false, true])
    func oversizedHostReplyFailsItsWaiter(immediate: Bool) async throws {
        let limit = 512
        let large = try #require(SettingsLinkPayload.encode(String(repeating: "a", count: limit)))
        let feature = if immediate {
            SettingsAppFeature(immediateRequests: ["large": { _ in large }])
        } else {
            SettingsAppFeature(requests: ["large": { _ in large }])
        }
        let host = startedHost(extraFeatures: [feature], maximumLineBytes: limit)
        let remote = linkedRemote(maximumLineBytes: limit)
        await #expect(throws: SettingsRequestError.failed(SettingsRequestError.frameTooLarge.localizedDescription)) {
            let _: String = try await remote.request("large", 0, patience: .seconds(2))
        }
        let reply: Int = try await remote.request("double", 21)
        #expect(reply == 42 && host.isLinked)
    }

    @Test("An approval edit whose committed reply cannot fit is refused before revocation or a write")
    func oversizedApprovalReplyIsRefusedBeforeCommit() async throws {
        typealias Link = ApprovalsSettingsLink
        let limit = 512
        let sender = SettingsURIApprovalGateTests.sender("com.example.remove", team: "TEAMA00001")
        let grants = SettingsURIDeputyGrants()
        grants.give(sender, .read)
        grants.giveIntents(.read)
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        gate.dialogDidEnd(.deny, sender: sender)
        SettingsURIHandler.addToWhitelist(bundleId: sender.bundleIdentifier, teamIdentifier: "TEAMA00001")
        let longID = "com.example." + String(repeating: "a", count: limit)
        SettingsURIHandler.addToWhitelist(bundleId: longID, codeHash: String(repeating: "ab", count: 20))
        let before = Link.StoredApprovals.read()
        let feature = Link.app(gate: gate, deputyGrants: grants)
        let host = startedHost(extraFeatures: [feature], maximumLineBytes: limit)
        let remote = linkedRemote(maximumLineBytes: limit)
        defer {
            #expect(Link.StoredApprovals.read() == before)
            #expect(grants.epoch == 0 && grants.currentEpoch == 0)
            #expect(grants.allows(sender, .read) && grants.allowsIntents(.read))
            #expect(gate.refusalsInARow == 1 && gate.cooldownCount == 1)
            #expect(host.isLinked)
        }

        let outcome = try await Link.requestEdit(.remove(bundleID: sender.bundleIdentifier), through: remote, patience: .seconds(2))
        #expect(outcome == .refused(.snapshotTooLarge))
    }

    @Test("An immediate approval edit commits before the next line in the batch")
    func immediateApprovalEditPrecedesNextLine() async throws {
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let id = "com.example.remove"
        SettingsURIHandler.addToWhitelist(bundleId: id, codeHash: "aa")
        var witnessed: Bool?
        let witness = SettingsAppFeature(commands: ["witness": { _ in
            witnessed = grants.epoch == 1 && !SettingsURIHandler.getWhitelist().contains(id)
        }])
        let host = startedHost(extraFeatures: [ApprovalsSettingsLink.app(gate: gate, deputyGrants: grants), witness])
        let edit = try #require(SettingsLinkPayload.encode(ApprovalsSettingsLink.Edit.remove(bundleID: id)))
        let batch = SettingsLinkMessage.request(id: UUID(), name: ApprovalsSettingsLink.edit, payload: edit).line
            + SettingsLinkMessage.command(name: "witness", payload: Data()).line
        try pipes.fromPeer.fileHandleForWriting.write(contentsOf: batch)
        #expect(await settingsLinkWait { witnessed != nil })
        #expect(witnessed == true)
        #expect(host.isLinked)
    }

    @Test("Immediate requests suppress the origin's settings echo and leave ordinary reloads enabled")
    func immediateRequestSuppressesSettingsEcho() async throws {
        let feature = SettingsAppFeature(immediateRequests: ["edit": { payload in
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
            return payload
        }])
        let host = startedHost(extraFeatures: [feature])
        let remote = linkedRemote()
        let reply: Int = try await remote.request("edit", 42)
        #expect(reply == 42)
        // The defaults observer debounces on the main queue for 200 ms.
        try await Task.sleep(for: .milliseconds(400))
        #expect(pipes.reloadCount == 0)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        #expect(await settingsLinkWait { pipes.reloadCount > 0 })
        #expect(host.isLinked)
    }

    @Test("The live request origin must still match and be sendable")
    func privacyRequestsRequireTheLiveEndpointPerMessage() {
        let origin = SettingsLinkEndpoint(
            input: pipes.fromPeer.fileHandleForReading,
            output: pipes.toPeer.fileHandleForWriting
        ) { _ in }
        let other = SettingsLinkEndpoint(input: Pipe().fileHandleForReading, output: Pipe().fileHandleForWriting) { _ in }
        defer {
            origin.close()
            other.close()
        }

        #expect(SettingsProcessHost.acceptsRequests(from: origin, generation: 1, activeLink: origin, generation: 1, hasChild: true))
        #expect(!SettingsProcessHost.acceptsRequests(from: origin, generation: 1, activeLink: other, generation: 1, hasChild: true))
        #expect(!SettingsProcessHost.acceptsRequests(from: origin, generation: 1, activeLink: origin, generation: 2, hasChild: true))
        #expect(!SettingsProcessHost.acceptsRequests(from: origin, generation: 1, activeLink: origin, generation: 1, hasChild: false))
        origin.close()
        #expect(!SettingsProcessHost.acceptsRequests(from: origin, generation: 1, activeLink: origin, generation: 1, hasChild: true))
    }

    @Test("A failed reply disables requests in the batch while final reload and Quit still arrive")
    func failedReplyStopsBothRequestLanes() async throws {
        var calls = [String]()
        let pipes = pipes
        let feature = SettingsAppFeature(
            requests: ["lateAsync": { payload in
                calls.append("late async")
                return payload
            }],
            immediateRequests: [
                "first": { payload in
                    calls.append("first")
                    // Leave the reader open for the host's startup messages. Fail the first reply itself.
                    try pipes.toPeer.fileHandleForReading.close()
                    return payload
                },
                "lateImmediate": { payload in
                    calls.append("late immediate")
                    return payload
                },
            ],
            reload: { calls.append("reload") }
        )
        let host = startedHost(extraFeatures: [feature], connectPeer: false, quit: { calls.append("quit") })

        let batch = ["lateAsync", "first", "lateImmediate", "lateAsync"].reduce(into: Data()) { batch, name in
            batch.append(SettingsLinkMessage.request(id: UUID(), name: name, payload: Data()).line)
        } + SettingsLinkMessage.settingsChanged.line + SettingsLinkMessage.quit.line

        try pipes.fromPeer.fileHandleForWriting.write(contentsOf: batch)
        #expect(await settingsLinkWait { calls.contains("quit") })
        await Task.yield()
        #expect(calls == ["first", "reload", "quit"])
        _ = host
    }

    @Test("An async handler that finishes after retirement cannot reply to the next child")
    func asyncReplyStaysWithItsOrigin() async throws {
        let first = LinkPipes()
        let replacement = LinkPipes()
        var peers = [first, replacement]
        var finish: CheckedContinuation<Void, Never>?
        var oldEnded: (@Sendable (Int32) -> Void)?
        let feature = SettingsAppFeature(requests: [
            "paused": { payload in
                await withCheckedContinuation { finish = $0 }
                return payload
            },
            "witness": { $0 },
        ])
        let host = SettingsProcessHost(
            app: .init(
                reloadSettings: {}, openInApp: { _ in }, pageChanged: { _ in }, quit: {},
                features: [feature]
            ),
            isEnabled: { true },
            launch: { _, onEnd in
                let peer = peers.removeFirst()
                if peer === first { oldEnded = onEnd }
                peer.connectPeer()
                return .init(
                    processIdentifier: -1, isRunning: { true },
                    fromChild: peer.fromPeer.fileHandleForReading, toChild: peer.toPeer.fileHandleForWriting
                )
            }
        )
        defer {
            finish?.resume()
            first.close()
            replacement.close()
        }
        #expect(host.show(pane: "General", simpleMode: false))
        first.end?.send(.request(id: UUID(), name: "paused", payload: Data()))
        #expect(await settingsLinkWait { finish != nil })
        let complete = try #require(finish)
        oldEnded?(0)
        #expect(await settingsLinkWait { !host.isLinked })
        #expect(host.show(pane: "General", simpleMode: false))
        // The replacement starts once the old link has drained (#421); the old handler then finishes while it is live.
        #expect(await settingsLinkWait { host.isLinked && replacement.end != nil })
        finish = nil
        complete.resume()
        await mainActorQueueDrained()

        let witness = UUID()
        let reply = SettingsLinkMessage.reply(id: witness, payload: Data(), failure: nil)
        replacement.end?.send(.request(id: witness, name: "witness", payload: Data()))
        #expect(await settingsLinkWait { replacement.messages.contains(reply) })
        #expect(replacement.messages.filter { if case .reply = $0 { true } else { false } } == [reply])
    }

    @Test("A request on an already closed link fails as disconnected, without a reply timeout")
    func requestFailsOnKnownClosedLink() async {
        let remote = SettingsRemote(writeLine: { _ in false })
        await #expect(throws: SettingsRequestError.disconnected) {
            let _: Int = try await remote.request("double", 1, patience: .milliseconds(20))
        }
    }

    @Test("A page is told when the settings process has ended")
    func pageHearsTheProcessEnd() async {
        let host = startedHost()
        #expect(calls.ends == 0)
        endProcess?(0)
        #expect(await settingsLinkWait { calls.ends == 1 })
        #expect(!host.isLinked)
    }

    @Test("The settings process hands a page the app's state, reads its store again and reloads after a defaults write")
    func settingsProcessTakesWhatTheAppSends() async {
        let calls = calls
        let reply = UUID()
        let session = SettingsProcessSession(
            navigationState: AppNavigationState(),
            side: SettingsProcessSession.ProcessSide(
                reloadSettings: {},
                showSettings: {},
                terminate: {},
                features: [SettingsChildFeature(
                    statuses: ["count": { calls.statuses.append(String(decoding: $0, as: UTF8.self)) }],
                    reload: { calls.reloads += 1 },
                    stores: ["profiles": { calls.storeReads.append("profiles") }]
                )],
                answered: { id, payload, _ in calls.statuses.append("reply \(id == reply) \(payload.map { String(decoding: $0, as: UTF8.self) } ?? "none")") }
            )
        )
        // Here the pipes' stand-in is the app, so the session reads what it writes.
        session.start(input: pipes.toPeer.fileHandleForReading, output: pipes.fromPeer.fileHandleForWriting, onClose: {})
        let app = SettingsLinkEndpoint(
            input: pipes.fromPeer.fileHandleForReading,
            output: pipes.toPeer.fileHandleForWriting,
            onMessage: { _ in }
        )
        defer { app.close() }
        app.send(.status(topic: "count", payload: Data("4".utf8)))
        app.send(.status(topic: "another page's topic", payload: Data("5".utf8)))
        app.send(.storeChanged(store: "profiles"))
        app.send(.command(name: "bump", payload: Data()))
        app.send(.reply(id: reply, payload: Data("9".utf8), failure: nil))
        app.send(.settingsChanged)
        #expect(
            await settingsLinkWait { calls.statuses == ["4", "reply true 9"] && calls.storeReads == ["profiles"] && calls.reloads > 0 },
            "Gave up waiting for the process to take the app's status, reply, store notice and settings notice; statuses \(calls.statuses), store reads \(calls.storeReads), reloads \(calls.reloads)"
        )
        #expect(calls.commands.isEmpty, "Commands are for the app")
    }

    @Test("A payload survives being encoded and decoded, and one of another type decodes to nothing")
    func payloads() throws {
        let data = try #require(SettingsLinkPayload.encode(["a": 1]))
        #expect(SettingsLinkPayload.decode([String: Int].self, from: data) == ["a": 1])
        #expect(SettingsLinkPayload.decode(Int.self, from: data) == nil)
    }

    @Test("The same value always encodes to the same bytes")
    func payloadsAreStable() {
        let value = ManyKeys()
        let first = SettingsLinkPayload.encode(value)
        #expect(first != nil)
        #expect((0 ..< 50).allSatisfy { _ in SettingsLinkPayload.encode(value) == first })
    }
}
