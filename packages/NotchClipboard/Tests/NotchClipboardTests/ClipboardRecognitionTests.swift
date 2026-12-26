//
//  ClipboardRecognitionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchClipboard
import Synchronization
import Testing

/// Stands in for Vision: it holds its caller's thread until the test opens
/// the gate, and counts who came in. No test here starts Vision itself.
private final class StandInReader: Sendable {
    struct Visits {
        var inside = 0
        var most = 0
        var total = 0
        var stale = 0
        var onSharedPool = 0
    }

    private let visits = Mutex(Visits())
    private let gate = DispatchSemaphore(value: 0)
    private let entered = AsyncStream<Void>.makeStream()

    var seen: Visits { visits.withLock { $0 } }

    func read(_: Data, permit: ClipboardGate.Permit) -> String {
        let queue = String(cString: __dispatch_queue_get_label(nil))
        let visit = visits.withLock { visits in
            visits.inside += 1
            visits.total += 1
            visits.most = max(visits.most, visits.inside)
            if !permit.current { visits.stale += 1 }
            if queue.hasSuffix(".cooperative") { visits.onSharedPool += 1 }
            return visits.total
        }
        entered.continuation.yield()
        // Each reader that gets through lets the next one follow.
        gate.wait()
        gate.signal()
        visits.withLock { $0.inside -= 1 }
        return "reading \(visit)"
    }

    /// Waits for the next reader to come in.
    func visitor() async {
        for await _ in entered.stream { break }
    }

    func open() {
        gate.signal()
    }
}

/// A running history with one stored picture whose text is still unread.
@MainActor
private struct Waiting {
    let harness: HistoryHarness
    let history: ClipboardHistory
    let reader = StandInReader()

    init() throws {
        harness = try HistoryHarness()
        var io = harness.board.io
        io.recognize = { [reader] in reader.read($0, permit: $1) }
        history = ClipboardHistory(context: harness.recorder.context, store: harness.fixture.store, io: io, session: { true })
        history.start(live: true)
        history.enable()
        history.configure(\.images, to: true)
        try harness.fixture.store.record(
            .image(Data("a picture".utf8)), app: nil, now: harness.recorder.now,
            settings: history.settings, permit: history.gate.issue()
        )
        history.process()
    }

    /// What is stored, read past any lock.
    func rows() throws -> [ClipRow] {
        var settings = ClipboardSettings.authorized
        settings.images = true
        return try harness.fixture.store.rows(now: harness.recorder.now, settings: settings, permit: ClipboardGate { true }.issue())
    }

    /// The picture's text once it is stored, or nil if it never is.
    func text() async throws -> String? {
        for _ in 0 ..< 2000 {
            if let text = try rows().first?.recognized { return text }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    func end() {
        reader.open()
        history.stop()
        harness.clean()
    }
}

@Suite("Clipboard text recognition", .serialized)
@MainActor
struct ClipboardRecognitionTests {
    @Test("Changes while a picture is read never start a second reading, and the last one still gets its text")
    func changesNeverOverlapReadings() async throws {
        let waiting = try Waiting()
        defer { waiting.end() }
        let history = waiting.history, reader = waiting.reader
        await reader.visitor()
        for round in 0 ..< 10 {
            history.configure(\.itemLimit, to: 20 + round)
            // Long enough for a second reading to come in, if one could.
            try await Task.sleep(for: .milliseconds(20))
            history.setUnlocked(false)
            history.setUnlocked(true)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(reader.seen.total == 1, "A change started another reading")
        reader.open()
        #expect(try await waiting.text() == "reading 2")
        let seen = reader.seen
        #expect(seen.most == 1 && seen.total == 2 && seen.stale == 0, "\(seen)")
        #expect(seen.onSharedPool == 0, "A reading held a thread of Swift's shared pool")
    }

    enum Revocation: CaseIterable {
        case lock, switchOff, clear, delete, stop
    }

    @Test("A reading that finishes too late stores nothing", arguments: Revocation.allCases)
    func lateReadingStoresNothing(_ revocation: Revocation) async throws {
        let waiting = try Waiting()
        defer { waiting.end() }
        let history = waiting.history
        await waiting.reader.visitor()
        // None of these may wait for the reading.
        switch revocation {
        case .lock: history.setUnlocked(false)
        case .switchOff: history.disable()
        case .clear: history.clear(revoke: false)
        case .delete:
            let owner = UUID()
            history.search(owner: owner, query: "")
            let row = try #require(history.browser.rows.first)
            #expect(history.edit(row.id, owner: owner, change: .delete))
        case .stop: history.stop()
        }
        #expect(waiting.reader.seen.inside == 1)
        waiting.reader.open()

        // Readings run in order, so once a later one is stored the late one is dealt with.
        let next = try Waiting()
        defer { next.end() }
        next.reader.open()
        #expect(try await next.text() == "reading 1")
        let rows = try waiting.rows()
        #expect(rows.allSatisfy { $0.recognized == nil })
        #expect(rows.isEmpty == (revocation == .clear || revocation == .delete))
        #expect(waiting.reader.seen.total == 1)
        #expect(history.error == nil)
    }
}
