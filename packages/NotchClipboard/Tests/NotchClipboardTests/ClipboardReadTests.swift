//
//  ClipboardReadTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchClipboard
import Testing

@Suite("Bounded automatic reads")
struct ClipboardReadTests {
    @Test func baselineNeverBackfillsAndConcealedTypesNeverRead() throws {
        let board = FakeBoard()
        let permit = ClipboardGate { true }.issue()
        let request = ClipboardRequest(settings: .authorized, previous: nil, context: nil, permit: permit)
        #expect(try request.read(board).baseline == 10)
        #expect(board.reads.isEmpty)
        var changed = request
        changed.previous = 9
        board.types = [["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]]
        #expect(try changed.read(board).clip == nil)
        board.types = [["org.nspasteboard.TransientType", "public.utf8-plain-text"]]
        #expect(try changed.read(board).clip == nil)
        board.types = [["public.utf8-plain-text"]]
        board.allowed = false
        #expect(try changed.read(board).baseline == nil)
        board.allowed = true
        board.foreground = "com.example.ignore"
        changed.settings.ignoredApps = ["com.example.ignore"]
        #expect(try changed.read(board).clip == nil)
        #expect(board.reads.isEmpty)
        changed.settings.ignoredApps = []
        board.types = [["public.utf8-plain-text", "org.nspasteboard.source", "NSStringPboardType"]]
        let result = try changed.read(board)
        #expect(result.clip == .text("harmless"))
        #expect(result.app == "com.example.ignore")
        #expect(board.reads == ["public.utf8-plain-text"])
    }

    @Test func racingReadsAreRejected() throws {
        let gate = ClipboardGate { true }
        let board = FakeBoard()
        let request = ClipboardRequest(settings: .authorized, previous: 9, context: nil, permit: gate.issue())
        board.onRead = { board.count += 1 }
        #expect(try request.read(board).clip == nil)
        board.onRead = { board.foreground = "another.app" }
        #expect(try request.read(board).clip == nil)
        board.onRead = { board.types = [["public.utf8-plain-text", "secret"]] }
        #expect(try request.read(board).clip == nil)
        board.onRead = { gate.invalidate() }
        #expect(throws: ClipboardFailure.revoked) { try request.read(board) }
    }
}

final class FakeBoard: ClipReading {
    var count = 10
    var allowed = true
    var foreground: String?
    var types: [[String]]? = [["public.utf8-plain-text"]]
    var reads = [String]()
    var onRead: (() -> Void)?
    var values = ["public.utf8-plain-text": Data("harmless".utf8)]

    func data(_ type: String, index: Int) -> Data? {
        reads.append(type)
        onRead?()
        return values[type]
    }
}

extension ClipboardReadTests {
    @Test func noAuthorizationAndExpiredRequestsDoNotTouchData() throws {
        let board = FakeBoard()
        var request = ClipboardRequest(settings: .init(), previous: 1, context: nil, permit: ClipboardGate { true }.issue())
        #expect(try request.read(board).baseline == nil)
        request.settings = .authorized
        request.deadline = .now
        #expect(try request.read(board).baseline == nil)
        #expect(board.reads.isEmpty)
    }

    @Test func timedOutReadDoesNotStartAnotherWorker() async throws {
        let worker = ClipboardWorker()
        let blocked = DispatchSemaphore(value: 0)
        defer { blocked.signal() }
        await #expect(throws: ClipboardFailure.unavailable) {
            try await worker.run(timeout: 0.01) {
                blocked.wait()
                return 10
            }
        }
        await #expect(throws: ClipboardFailure.unavailable) { try await worker.run { 11 } }
        let second = ClipboardWorker()
        #expect(try await second.run { 42 } == 42)
    }
}

extension ClipboardReadTests {
    @Test func anEmptyBoardIsDistinctFromUnavailableMetadata() throws {
        let permit = ClipboardGate { true }.issue()
        let board = FakeBoard()
        board.types = nil
        #expect(throws: ClipboardFailure.unsafePaste) { try PriorClipboard.snapshot(board, permit: permit) }
        board.types = [[]]
        #expect(throws: ClipboardFailure.unsafePaste) { try PriorClipboard.snapshot(board, permit: permit) }
        board.types = []
        let empty = try PriorClipboard.snapshot(board, permit: permit)
        #expect(empty.count == board.count)
        #expect(empty.contents.isEmpty)
        #expect(board.reads.isEmpty)
        board.allowed = false
        #expect(throws: ClipboardFailure.unsafePaste) { try PriorClipboard.snapshot(board, permit: permit) }
    }
}
