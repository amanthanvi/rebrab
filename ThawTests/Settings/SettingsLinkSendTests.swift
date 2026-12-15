//
//  SettingsLinkSendTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// What each send says it did, and that a message over its limit never reaches the other end (#428).
@Suite("Settings link sends", .serialized, .scratchDefaults)
@MainActor
struct SettingsLinkSendTests {
    // MARK: The settings process's sends

    /// A remote that records every line it is asked to write.
    private final class Lines {
        var written = [Data]()
        var accepts = true
    }

    private func remote(bound: Int = SettingsLinkMessage.maximumLineBytes, lines: Lines) -> SettingsRemote {
        SettingsRemote(maximumLineBytes: bound, writeLine: { line in
            lines.written.append(line)
            return lines.accepts
        })
    }

    @Test("A command that fits is sent, and says so")
    func commandSent() {
        let lines = Lines()
        #expect(remote(lines: lines).perform("tools.refresh") == .sent)
        #expect(remote(lines: lines).perform("hotkeys.recording", true) == .sent)
        #expect(lines.written.count == 2)
    }

    @Test("A command over its limit writes nothing and says tooLarge, by the cheap bound or by the whole line")
    func commandTooLarge() {
        let lines = Lines()
        let remote = remote(bound: 512, lines: lines)
        #expect(remote.perform("tools.perform", String(repeating: "a", count: 600)) == .tooLarge, "the cheap bound")
        // 370 characters is 372 bytes of payload, 496 of base64, under 512, but the line around it is 545 (a command has no
        // id, so 340 would fit). Only the whole-line check can refuse it, and it must say too large, not closed.
        #expect(remote.perform("tools.perform", String(repeating: "a", count: 370)) == .tooLarge, "the line")
        #expect(lines.written.isEmpty)
    }

    @Test("A write the link refuses says closed")
    func commandClosed() {
        let lines = Lines()
        lines.accepts = false
        #expect(remote(lines: lines).perform("tools.refresh") == .closed)
        #expect(lines.written.count == 1, "it was tried, once")
    }

    @Test("A payload that won't encode says unencodable and writes nothing")
    func commandUnencodable() {
        let lines = Lines()
        #expect(remote(lines: lines).perform("tools.perform", Double.nan) == .unencodable)
        #expect(lines.written.isEmpty)
    }

    @Test("A request over its entry's limit throws frameTooLarge before anything is written, and one under it is written")
    func requestChecksItsEntry() async {
        let lines = Lines()
        let remote = remote(lines: lines)
        // 25,000 characters is over what a 32 KiB entry can hold once encoded (base64 of 25,002 bytes), and well under the ceiling.
        let large = String(repeating: "a", count: 25_000)
        await #expect(throws: SettingsRequestError.frameTooLarge) {
            let _: Int = try await remote.request("privacy.editApprovals", large, patience: .milliseconds(50))
        }
        #expect(lines.written.isEmpty)
        // The same bytes under a request that keeps the ceiling are written; nobody answers, so it gives up.
        await #expect(throws: SettingsRequestError.noAnswer) {
            let _: Int = try await remote.request("displays.commit", large, patience: .milliseconds(50))
        }
        #expect(lines.written.count == 1)
    }

    @Test("A request whose entry is 4 KiB refuses 5 KiB and sends a UUID")
    func smallEntriesBindTheirRequests() async {
        let lines = Lines()
        let remote = remote(lines: lines)
        await #expect(throws: SettingsRequestError.frameTooLarge) {
            let _: Int = try await remote.request("profiles.undo", String(repeating: "a", count: 5000), patience: .milliseconds(50))
        }
        #expect(lines.written.isEmpty)
        await #expect(throws: SettingsRequestError.noAnswer) {
            let _: Int = try await remote.request("profiles.undo", UUID(), patience: .milliseconds(50))
        }
        #expect(lines.written.count == 1)
    }

    @Test("A request whose line is too large for its limit but whose payload passes the cheap bound still throws")
    func requestChecksTheLine() async {
        let lines = Lines()
        // 342 bytes of payload is 456 of base64, under 512, but the line around it is not.
        let remote = remote(bound: 512, lines: lines)
        await #expect(throws: SettingsRequestError.frameTooLarge) {
            let _: Int = try await remote.request("displays.commit", String(repeating: "a", count: 340), patience: .milliseconds(50))
        }
        #expect(lines.written.isEmpty)
    }

    // MARK: An endpoint's sends

    @MainActor
    private struct Link {
        let toPeer = Pipe()
        let fromPeer = Pipe()
        let endpoint: SettingsLinkEndpoint

        init(bound: Int) {
            endpoint = SettingsLinkEndpoint(
                input: fromPeer.fileHandleForReading,
                output: toPeer.fileHandleForWriting,
                maximumLineBytes: bound,
                onMessage: { _ in }
            )
        }

        /// What the other end has been sent, once the endpoint closes its output.
        func sent() -> Data {
            endpoint.close(disconnectPipes: true)
            return toPeer.fileHandleForReading.readDataToEndOfFile()
        }
    }

    @Test("An endpoint sends what fits and says sent")
    func endpointSends() {
        let link = Link(bound: SettingsLinkMessage.maximumLineBytes)
        #expect(link.endpoint.sendResult(.status(topic: "tools.status", payload: Data("1".utf8))) == .sent)
        #expect(link.endpoint.sendResult(.show(pane: "About")) == .sent)
        #expect(link.sent().split(separator: 0x0A).count == 2)
    }

    @Test("An endpoint writes nothing for a status over its limit, by the cheap bound or by the whole line")
    func endpointRefusesOverBudgetStatus() {
        let link = Link(bound: 512)
        #expect(link.endpoint.sendResult(.status(topic: "tools.status", payload: Data(count: 600))) == .tooLarge, "the cheap bound")
        // 360 bytes is 480 of base64, under 512, but the line around it is over.
        #expect(link.endpoint.sendResult(.status(topic: "tools.status", payload: Data(count: 360))) == .tooLarge, "the line")
        #expect(link.endpoint.sendResult(.status(topic: "tools.status", payload: Data(count: 10))) == .sent)
        #expect(link.sent().split(separator: 0x0A).count == 1)
    }

    @Test("An endpoint checks the limit for the name: a 3,500-byte request is refused under a 4 KiB entry and sent under the ceiling")
    func endpointChecksTheLimitForTheName() {
        let link = Link(bound: SettingsLinkMessage.maximumLineBytes)
        let narrowed = SettingsLinkMessage.request(id: UUID(), name: "profiles.undo", payload: Data(count: 3500))
        let open = SettingsLinkMessage.request(id: UUID(), name: "displays.commit", payload: Data(count: 3500))
        #expect(link.endpoint.sendResult(narrowed) == .tooLarge, "4,668 bytes of base64 against 4 KiB")
        #expect(!link.endpoint.sendChecked(narrowed), "sendChecked goes through the same check")
        #expect(link.endpoint.sendChecked(open))
        #expect(link.sent().split(separator: 0x0A).count == 1, "only the one under the ceiling was written")
    }

    @Test("An endpoint that has stopped sending, or closed, says closed and writes nothing")
    func endpointClosed() {
        let stopped = Link(bound: 512)
        stopped.endpoint.stopSending()
        #expect(stopped.endpoint.sendResult(.show(pane: nil)) == .closed)
        #expect(stopped.endpoint.sendResult(.status(topic: "tools.status", payload: Data(count: 600))) == .closed, "closed outranks too large")
        #expect(stopped.sent().isEmpty)
        let closed = Link(bound: 4096)
        closed.endpoint.close()
        #expect(closed.endpoint.sendResult(.quit) == .closed)
        #expect(!closed.endpoint.sendChecked(.quit))
    }

    @Test("The failure reply that stands in for a refused reply fits the least limit a link can have")
    func fallbackReplyFitsTheFloor() {
        let reply = SettingsLinkMessage.reply(id: UUID(), payload: nil, failure: SettingsRequestError.frameTooLarge.localizedDescription)
        #expect(SettingsLinkMessage.minimumLineBytes == 512)
        #expect(SettingsLinkMessage.fits(reply.line, maximumLineBytes: SettingsLinkMessage.minimumLineBytes))
        #expect(reply.line.count < 200, "well inside it")
    }

    // MARK: The host's sends

    private func host(
        bound: Int,
        child: FakeSettingsChild,
        features: [SettingsAppFeature]
    ) -> SettingsProcessHost {
        let side = SettingsProcessHost.AppSide(
            reloadSettings: {},
            openInApp: { _ in },
            pageChanged: { _ in },
            quit: {},
            features: features
        )
        return SettingsProcessHost(
            app: side,
            isEnabled: { true },
            launch: { try child.launch(arguments: $0, onEnd: $1) },
            childArguments: [],
            maximumLineBytes: bound
        )
    }

    @Test("An immediate handler is given the table's limit for its reply, clamped to the link's bound", arguments: [512, 20_000, SettingsLinkMessage.maximumLineBytes])
    func immediateHandlerSeesTheReplyLimit(bound: Int) async throws {
        var seen = [String: Int]()
        let feature = SettingsAppFeature(immediateRequests: [
            "privacy.editApprovals": { _ in
                seen["privacy.editApprovals"] = SettingsLinkMessage.replyLineLimit
                return Data("1".utf8)
            },
            "revealLock.confirm": { _ in
                seen["revealLock.confirm"] = SettingsLinkMessage.replyLineLimit
                return Data("1".utf8)
            },
        ])
        let child = FakeSettingsChild()
        let host = host(bound: bound, child: child, features: [feature])
        #expect(host.show(pane: "About", simpleMode: false))
        let launched = try #require(child.launches.first)
        launched.end.send(.request(id: UUID(), name: "privacy.editApprovals", payload: Data()))
        launched.end.send(.request(id: UUID(), name: "revealLock.confirm", payload: Data()))
        #expect(await settingsLinkWait { seen.count == 2 })
        for (name, limit) in seen {
            #expect(limit == SettingsLinkBudget.limit(.reply, name, bound: bound), "\(name) at \(bound)")
        }
    }

    // MARK: The floor

    @Test("A log names only what the table registers, and anything else by a fixed word")
    func logsNameOnlyRegisteredNames() {
        typealias Budget = SettingsLinkBudget
        #expect(Budget.subject(.init(kind: .status, name: "tools.status")).logToken == "tools.status")
        #expect(Budget.subject(.init(kind: .reply, name: "profiles.undo")).logToken == "profiles.undo")
        #expect(Budget.subject(.init(kind: .status, name: "made.up\nname")).logToken == "unknown")
        #expect(Budget.subject(.init(kind: .request, name: "tools.status")).logToken == "unknown", "registered under another kind")
        #expect(Budget.subject(nil).logToken == "unknown")
    }

    @Test("The host's replies and status watcher go through the table")
    func hostSendsUseTheTable() throws {
        let host = try SettingsLinkSources.read("Thaw/Settings/Process/SettingsProcessHost.swift")
        #expect(host.contains("SettingsLinkBudget.settles(result)"), "a watcher marks a status only when its result settles it")
        let requests = try SettingsLinkSources.read("Thaw/Settings/Process/SettingsProcessHost+Requests.swift")
        #expect(requests.contains("SettingsLinkBudget.limit(.reply, name, bound: endpoint.maximumLineBytes)"))
        #expect(requests.contains("SettingsLinkBudget.limit(.reply, requestName, bound: endpoint.maximumLineBytes)"))
    }

    @Test("Each place that takes a line limit refuses one under the floor")
    func floorIsCheckedWhereTheLimitIsTaken() throws {
        let check = "precondition(maximumLineBytes >= SettingsLinkMessage.minimumLineBytes"
        for path in [
            "Thaw/Settings/Process/SettingsLinkEndpoint.swift",
            "Thaw/Settings/Process/SettingsProcessHost.swift",
            "Thaw/Settings/Process/SettingsLinkFeature.swift",
        ] {
            let source = try SettingsLinkSources.read(path)
            #expect(source.contains(check), "\(path) checks its limit against the floor")
        }
    }
}
