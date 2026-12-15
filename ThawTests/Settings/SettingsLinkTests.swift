//
//  SettingsLinkTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@Suite("Settings process link")
struct SettingsLinkTests {
    @Test("A message survives being written as a line", arguments: [
        SettingsLinkMessage.show(pane: "General"),
        .show(pane: nil),
        .settingsChanged,
        .openInApp(pane: "Menu Bar Layout"),
        .openInApp(pane: "Menu Bar Layout", frame: CGRect(x: -1533, y: 129, width: 1018, height: 720)),
        .pageChanged(pane: "About"),
        .quit,
        .shownInApp,
        .status(topic: "modules", payload: Data(#"{"on":true}"#.utf8)),
        .command(name: "appearance.preview", payload: Data()),
        .storeChanged(store: "profiles"),
        .request(id: UUID(uuidString: "0B6C7E0E-5C0E-4F0F-9A51-1D2C3B4A5E6F") ?? UUID(), name: "profiles.perform", payload: Data("{}".utf8)),
        .reply(id: UUID(uuidString: "0B6C7E0E-5C0E-4F0F-9A51-1D2C3B4A5E6F") ?? UUID(), payload: Data("1".utf8), failure: nil),
        .reply(id: UUID(uuidString: "0B6C7E0E-5C0E-4F0F-9A51-1D2C3B4A5E6F") ?? UUID(), payload: nil, failure: "No such profile"),
    ])
    func roundTrip(message: SettingsLinkMessage) {
        #expect(message.line.last == 0x0A)
        #expect(SettingsLinkMessage(line: message.line.dropLast()) == message)
    }

    @Test("A line that isn't a message is dropped")
    func strayLine() {
        #expect(SettingsLinkMessage(line: Data("some log line".utf8)) == nil)
        #expect(SettingsLinkMessage(line: Data()) == nil)
    }

    @Test("The settings link no longer accepts updater messages", arguments: [
        #"{"checkForUpdates":{}}"#,
        #"{"updatesState":{"canCheck":true}}"#,
    ])
    func ignoresLegacyUpdaterMessages(json: String) {
        #expect(SettingsLinkMessage(line: Data(json.utf8)) == nil)
    }

    @Test("Two ends of a pipe pass messages in order, and a closed pipe ends the link")
    @MainActor
    func endpoints() async {
        let toChild = Pipe()
        let fromChild = Pipe()
        var received = [SettingsLinkMessage]()
        var endpoints = [SettingsLinkEndpoint]()
        await confirmation("the child end closes") { closed in
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                endpoints.append(SettingsLinkEndpoint(
                    input: toChild.fileHandleForReading,
                    output: fromChild.fileHandleForWriting,
                    onMessage: { received.append($0) },
                    onClose: {
                        closed()
                        done.resume()
                    }
                ))
                let app = SettingsLinkEndpoint(
                    input: fromChild.fileHandleForReading,
                    output: toChild.fileHandleForWriting,
                    onMessage: { _ in }
                )
                endpoints.append(app)
                app.send(.show(pane: "About"))
                app.send(.settingsChanged)
                try? toChild.fileHandleForWriting.close()
            }
        }
        endpoints.forEach { $0.close() }
        #expect(received == [.show(pane: "About"), .settingsChanged])
    }

    @Test("Both kinds of endpoint accept the line limit and discard an oversized line until the next newline",
          arguments: [false, true])
    @MainActor
    func endpointBoundsLineBeforeDecoding(hostReceives: Bool) async throws {
        let inbound = Pipe()
        let outbound = Pipe()
        let id = UUID()
        let boundary = if hostReceives {
            SettingsLinkMessage.request(id: id, name: "privacy.approvalsSnapshot", payload: Data("{}".utf8))
        } else {
            SettingsLinkMessage.reply(id: id, payload: Data(#"{"rows":[]}"#.utf8), failure: nil)
        }
        var received: [SettingsLinkMessage] = []
        let endpoint = SettingsLinkEndpoint(
            input: inbound.fileHandleForReading,
            output: outbound.fileHandleForWriting,
            onMessage: { received.append($0) }
        )
        let writer = inbound.fileHandleForWriting
        defer {
            endpoint.close()
            try? writer.close()
        }

        let limit = SettingsLinkMessage.maximumLineBytes
        var line = Data(boundary.line.dropLast())
        line.append(Data(repeating: 0x20, count: limit - line.count))
        #expect(SettingsLinkMessage(line: line) == boundary)
        #expect(SettingsLinkMessage(line: line + Data([0x20])) == nil)

        try await Task.detached { [line] in try writer.write(contentsOf: line) }.value
        try #require(await settingsLinkWait(timeout: .seconds(15)) { endpoint.bufferedLineByteCount == limit })
        #expect(received.isEmpty)
        try writer.write(contentsOf: Data([0x0A]))
        try #require(await settingsLinkWait(timeout: .seconds(5)) { received.count == 1 })

        try await Task.detached { [line] in try writer.write(contentsOf: line) }.value
        try #require(await settingsLinkWait(timeout: .seconds(15)) { endpoint.bufferedLineByteCount == limit })
        try writer.write(contentsOf: Data([0x20]))
        try #require(await settingsLinkWait(timeout: .seconds(5)) { endpoint.bufferedLineByteCount == 0 })
        // Two more unterminated chunks of the discarded line buffer nothing; the next LF ends it. If they were kept, the
        // line below would decode as " \t {settingsChanged}" (JSON allows the leading blanks) and the last check would fail.
        for fragment in [Data([0x20]), Data([0x09, 0x20])] {
            try writer.write(contentsOf: fragment)
        }
        try writer.write(contentsOf: SettingsLinkMessage.settingsChanged.line + SettingsLinkMessage.quit.line)
        try #require(await settingsLinkWait(timeout: .seconds(5)) { received.last == .quit })
        #expect(received == [boundary, .quit])
    }

    @Test("The shared ceiling covers the Profiles policy through both base64 layers")
    @MainActor
    func profilesImportBudgetFitsSettingsFrame() throws {
        let limit = SettingsLinkMessage.maximumLineBytes
        let importLimit = ProfileImportPolicy.maxBytes
        try #require(importLimit < limit)
        let emptyAction = try #require(SettingsLinkPayload.encode(ProfilePageAction.importFile(Data())))
        let emptyFrame = SettingsLinkMessage.request(id: UUID(), name: ProfilesLink.perform, payload: Data()).line
        // Every inner base64 byte could become an escaped slash. That ASCII alphabet and
        // the fixed action wrapper cannot produce a slash in the outer base64.
        let escapedActionBytes = emptyAction.count + 2 * Self.base64Bytes(importLimit)
        let maximumFrameBytes = emptyFrame.count - 1 + Self.base64Bytes(escapedActionBytes)
        #expect(maximumFrameBytes < limit)
    }

    private static func base64Bytes(_ count: Int) -> Int {
        4 * ((count + 2) / 3)
    }

    @Test("The host endpoint receives a Profiles import at the file limit")
    @MainActor
    func endpointReceivesProfileImportAtTheLimit() async throws {
        let version = ProfileExportBundle.supportedVersion
        var file = Data(#"{"version":\#(version),"entries":[{"profile":{"name":"Fixture"}}]}"#.utf8)
        let bundle = try JSONDecoder().decode(ProfileExportBundle.self, from: file)
        try ProfileImportPolicy.validate(bundle)
        file.append(Data(repeating: 0x20, count: ProfileImportPolicy.maxBytes - file.count))
        #expect(file.count == ProfileImportPolicy.maxBytes)
        let action = try #require(SettingsLinkPayload.encode(ProfilePageAction.importFile(file)))
        let request = SettingsLinkMessage.request(id: UUID(), name: ProfilesLink.perform, payload: action)
        let received = try await Self.receiveThroughEndpoint([request])
        try #require(received == [request])
        guard case let .request(_, name, payload) = received[0],
              case let .importFile(imported) = SettingsLinkPayload.decode(ProfilePageAction.self, from: payload) else {
            Issue.record("The host did not receive a Profiles import")
            return
        }
        #expect(name == ProfilesLink.perform && imported == file)
    }

    @Test("The child endpoint receives a 6,000-row approvals snapshot and committed reply")
    @MainActor
    func endpointReceivesLargeApprovalsReplies() async throws {
        typealias Link = ApprovalsSettingsLink
        let prefix = "com.example." + String(repeating: "a", count: 1009)
        let hash = String(repeating: "ab", count: 20)
        let rows = (0..<6000).map { Link.SnapshotRow(bundleID: "\(prefix).\($0)", pin: .codeHash(hash)) }
        let snapshot = Link.Snapshot(rows: rows, isEnabled: true)
        let payloads = [try #require(SettingsLinkPayload.encode(snapshot)),
                        try #require(SettingsLinkPayload.encode(Link.Outcome.committed(snapshot)))]
        let replies = payloads.map { SettingsLinkMessage.reply(id: UUID(), payload: $0, failure: nil) }
        let received = try await Self.receiveThroughEndpoint(replies)
        #expect(received == replies)
    }

    @MainActor
    private static func receiveThroughEndpoint(_ messages: [SettingsLinkMessage]) async throws -> [SettingsLinkMessage] {
        let inbound = Pipe()
        let outbound = Pipe()
        var received: [SettingsLinkMessage] = []
        var closed = false
        let endpoint = SettingsLinkEndpoint(
            input: inbound.fileHandleForReading,
            output: outbound.fileHandleForWriting,
            onMessage: { received.append($0) },
            onClose: { closed = true }
        )
        let writer = inbound.fileHandleForWriting
        defer {
            endpoint.close()
            try? writer.close()
        }
        try await Task.detached {
            for message in messages {
                try writer.write(contentsOf: message.line)
            }
            try writer.close()
        }.value
        try #require(await settingsLinkWait(timeout: .seconds(15)) { closed })
        return received
    }

    @Test("Only enabled, non-Simple-Mode opens of local panes use the settings process")
    func route() {
        #expect(SettingsProcessRoute.runsInOwnProcess(pane: "General", simpleMode: false, isEnabled: true))
        #expect(!SettingsProcessRoute.runsInOwnProcess(pane: "General", simpleMode: false, isEnabled: false))
        #expect(!SettingsProcessRoute.runsInOwnProcess(pane: "General", simpleMode: true, isEnabled: true))
        #expect(!SettingsProcessRoute.runsInOwnProcess(pane: "Menu Bar Layout", simpleMode: false, isEnabled: true))
        #expect(SettingsProcessRoute.runsInOwnProcess(pane: "Visibility", simpleMode: false, isEnabled: true))
    }

    @Test("Every pane the settings process keeps is one of the app's panes")
    func ownProcessPanesExist() {
        #expect(SettingsProcessRoute.ownProcessPanes.allSatisfy { SettingsNavigationIdentifier(rawValue: $0) != nil })
    }

    @Test("The launch pane follows the settings argument")
    func launchPane() {
        #expect(SettingsProcessRoute.launchPane(in: ["Rebrab", "--settings", "The Lab"]) == "The Lab")
        #expect(SettingsProcessRoute.launchPane(in: ["Rebrab", "--settings"]) == nil)
        #expect(SettingsProcessRoute.launchPane(in: ["Rebrab"]) == nil)
    }
}
