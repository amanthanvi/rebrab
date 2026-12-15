//
//  SettingsProcessHostRetireTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Testing
@testable import Thaw

/// What the app does when a write to its settings process fails, and for a request too large for its name (#428).
@Suite("Settings process host: a failed write and an over-limit request", .serialized, .scratchDefaults)
@MainActor
struct SettingsProcessHostRetireTests {
    @MainActor
    private final class Counts {
        var quits = 0
        var processEnds = 0
        var immediateRuns = 0
        var asyncRuns = 0
    }

    /// The clock stands still and the sleeper never wakes, so a stalled main actor can't run out a drain before the test's
    /// own messages arrive; waits for what the test observes keep their wall-clock bounds.
    private func host(child: FakeSettingsChild, counts: Counts) -> SettingsProcessHost {
        let clock = ContinuousClock.now
        let sleeper = ControlledDrainSleeper()
        let feature = SettingsAppFeature(
            requests: ["profiles.undo": { _ in
                counts.asyncRuns += 1
                return Data("1".utf8)
            }],
            immediateRequests: ["privacy.editApprovals": { _ in
                counts.immediateRuns += 1
                return Data("1".utf8)
            }],
            processEnded: { counts.processEnds += 1 }
        )
        let side = SettingsProcessHost.AppSide(
            reloadSettings: {},
            openInApp: { _ in },
            pageChanged: { _ in },
            quit: { counts.quits += 1 },
            features: [feature]
        )
        return SettingsProcessHost(
            app: side,
            isEnabled: { true },
            launch: { try child.launch(arguments: $0, onEnd: $1) },
            childArguments: [],
            drainTimeout: .seconds(2),
            now: { clock },
            sleepUntil: { try await sleeper.sleep(until: $0) }
        )
    }

    /// Closes the child's read end, so the host's next write fails. It stays in the same main-actor turn, so a queued
    /// status can't write to the broken pipe before the test does.
    private func breakWrites(_ endpoint: SettingsLinkEndpoint) throws {
        endpoint.stopReading(closeInput: true)
        let deadline = ContinuousClock.now + .seconds(5)
        while !endpoint.isInputClosed, ContinuousClock.now < deadline {
            Darwin.usleep(1000)
        }
        try #require(endpoint.isInputClosed)
    }

    @Test("A failed write retires the link once, and a quit the process had already sent is still read")
    func failedWriteRetiresOnce() async throws {
        let child = FakeSettingsChild()
        let counts = Counts()
        let host = host(child: child, counts: counts)
        #expect(host.show(pane: "About", simpleMode: false))
        let launched = try #require(child.launches.first)
        try breakWrites(launched.end)
        try #require(host.link?.acceptsRequests == true)

        #expect(host.send(status: "test.status", payload: Data("1".utf8)) == .closed)
        #expect(host.link == nil)
        #expect(host.retiringGeneration == 1)
        #expect(host.retiringLink?.isSendingClosed == true)
        #expect(host.send(status: "test.status", payload: Data("2".utf8)) == .closed, "nothing is sent to a retired link")
        #expect(host.retiringGeneration == 1)

        launched.end.send(.quit)
        #expect(await settingsLinkWait(timeout: .seconds(10)) { counts.quits == 1 })
        launched.onEnd(0)
        try launched.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait(timeout: .seconds(10)) { counts.processEnds == 1 })
        #expect(host.retiringGeneration == nil)
        #expect(counts.processEnds == 1)
        #expect(counts.quits == 1)
    }

    @Test("A write failure on a link that is not the current one, or from another generation, retires nothing")
    func staleFailureRetiresNothing() async throws {
        let child = FakeSettingsChild()
        let host = host(child: child, counts: Counts())
        #expect(host.show(pane: "About", simpleMode: false))
        let launched = try #require(child.launches.first)
        let current = try #require(host.link)
        host.sendFailed(on: launched.end, generation: host.generation)
        #expect(host.link === current, "another endpoint's failure")
        host.sendFailed(on: current, generation: host.generation + 1)
        #expect(host.link === current, "another generation's failure")
        #expect(host.retiringGeneration == nil)
        host.sendFailed(on: current, generation: host.generation)
        #expect(host.link == nil)
        #expect(host.retiringGeneration == 1)
    }

    private func requestLine(_ name: String, bytes: Int, id: UUID) -> Data {
        SettingsLinkMessage.request(id: id, name: name, payload: Data(count: bytes)).line
    }

    @Test("A request over its name's limit gets the link's too-large words and never reaches its handler")
    func oversizedRequestIsRefusedBeforeItsHandler() async throws {
        let child = FakeSettingsChild()
        let counts = Counts()
        let host = host(child: child, counts: counts)
        #expect(host.show(pane: "About", simpleMode: false))
        let launched = try #require(child.launches.first)
        let words = SettingsRequestError.frameTooLarge.localizedDescription
        let immediate = UUID()
        let deferred = UUID()
        // 40 KiB is over the 32 KiB entry; 5 KiB is over the 4 KiB one. Both are well under what the link reads.
        #expect(launched.end.writeLine(requestLine("privacy.editApprovals", bytes: 40 * 1024, id: immediate)))
        #expect(launched.end.writeLine(requestLine("profiles.undo", bytes: 5 * 1024, id: deferred)))
        func refused(_ id: UUID) -> Bool {
            child.received.contains(.reply(id: id, payload: nil, failure: words))
        }
        #expect(await settingsLinkWait(timeout: .seconds(10)) { refused(immediate) && refused(deferred) })
        #expect(counts.immediateRuns == 0)
        #expect(counts.asyncRuns == 0)
    }

    @Test("A request under its name's limit still runs its handler")
    func requestUnderTheLimitRuns() async throws {
        let child = FakeSettingsChild()
        let counts = Counts()
        let host = host(child: child, counts: counts)
        #expect(host.show(pane: "About", simpleMode: false))
        let launched = try #require(child.launches.first)
        let immediate = UUID()
        let deferred = UUID()
        #expect(launched.end.writeLine(requestLine("privacy.editApprovals", bytes: 20_000, id: immediate)))
        #expect(launched.end.writeLine(requestLine("profiles.undo", bytes: 2000, id: deferred)))
        #expect(await settingsLinkWait(timeout: .seconds(10)) { counts.immediateRuns == 1 && counts.asyncRuns == 1 })
    }
}
