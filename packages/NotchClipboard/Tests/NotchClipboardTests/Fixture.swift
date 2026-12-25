//
//  Fixture.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation
@testable import NotchClipboard
import NotchCoreUI
import NotchModuleTestSupport
import Synchronization
import Testing

struct Fixture {
    let path = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    let keys = ScratchKeys()
    let gate = ClipboardGate { true }
    var store: ClipboardStore { ClipboardStore(path: path, keys: keys) }

    func remove() {
        try? FileManager.default.removeItem(at: path)
    }
}

final class ScratchKeys: ClipboardKeyProviding, Sendable {
    let keys = Mutex([ClipboardKey: SymmetricKey]())
    let refuses = Mutex(false)

    func key(_ account: ClipboardKey, create: Bool) throws -> SymmetricKey {
        try keys.withLock { stored in
            if let existing = stored[account] { return existing }
            guard create else { throw ClipboardFailure.unavailable }
            let key = SymmetricKey(size: .bits256)
            stored[account] = key
            return key
        }
    }

    func delete(_ account: ClipboardKey) throws {
        guard !refuses.withLock({ $0 }) else { throw ClipboardFailure.failedClear }
        keys.withLock { $0[account] = nil }
    }
}

/// Runs work that reads text with Vision, one piece at a time and off
/// Swift's shared thread pool. Vision needs a free thread of that pool to
/// finish, and a test holds one while it waits for Vision. Three such tests
/// at once hold every thread of a three-core Mac and never end.
enum VisionQueue {
    private static let queue = DispatchQueue(label: "NotchClipboardTests.Vision")

    static func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}

extension ClipboardSettings {
    static var authorized: ClipboardSettings {
        var settings = ClipboardSettings()
        settings.recording = true
        settings.privacy = true
        settings.disclosure = currentDisclosure
        return settings
    }
}

@MainActor
final class SimulatedClipboard {
    struct State {
        var count = 10
        var value = "already on the clipboard"
        var observations = [Int?]()
        var requests = 0
        var snapshots = 0
    }

    let state = Mutex(State())
    var activate = true
    var focused = true
    var expectedTarget: PasteTarget?
    var refusesWrite = false
    var clearInstead = false
    var canSend = true
    var postGranted = true
    var writeAttempts = 0
    var key: UInt16? = 9
    var sentKey: UInt16?
    var onActivate: () -> Void = {}
    var sent = 0
    var writes = [ClipContents]()
    var onWait: () async -> Void = {}
    var onRead: @Sendable () async -> Void = {}
    var onSnapshot: @Sendable () async -> Void = {}

    func copy(_ value: String) {
        state.withLock {
            $0.count += 1
            $0.value = value
        }
    }

    var value: String { state.withLock { $0.value } }
    var observations: [Int?] { state.withLock { $0.observations } }

    var io: ClipboardIO {
        ClipboardIO(
            read: { [self, onRead] request in
                let result = state.withLock { value in
                    value.observations.append(request.previous)
                    let changed = request.previous.map { $0 != value.count } ?? false
                    return ClipObservation(baseline: value.count, clip: changed ? .text(value.value) : nil, app: "dev.fixture")
                }
                await onRead()
                return result
            },
            prompt: { [self] _ in state.withLock { $0.requests += 1 } },
            snapshot: { [self, onSnapshot] _ in
                let previous = state.withLock {
                    $0.snapshots += 1
                    return PriorClipboard(count: $0.count, contents: [[ClipboardFilter.text: Data($0.value.utf8)]])
                }
                await onSnapshot()
                return previous
            },
            write: { [self] contents, expected in
                writeAttempts += 1
                guard !refusesWrite else { return .refused }
                let cleared = clearInstead
                clearInstead = false
                let count = state.withLock { value -> Int? in
                    if let expected, expected != value.count { return nil }
                    value.count += 1
                    value.value = cleared ? "" : contents.first?[ClipboardFilter.text].flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    return value.count
                }
                guard let count else { return .superseded }
                if cleared { return .cleared(count) }
                writes.append(contents)
                return .written(count)
            },
            activate: { [self] _ in onActivate(); return activate },
            focused: { [self] target in focused && (expectedTarget == nil || expectedTarget == target) },
            canPost: { [self] in postGranted },
            pasteKey: { [self] in key },
            send: { [self] _, code in
                guard canSend, code == key else { return false }
                sent += 1
                sentKey = code
                return true
            },
            wait: { [self] in await onWait() }
        )
    }
}

@MainActor
struct HistoryHarness {
    let fixture = Fixture()
    let board = SimulatedClipboard()
    let recorder: ContextRecorder

    init() throws {
        recorder = try ContextRecorder(module: "clipboard", permissionStatus: { _ in .granted })
    }

    func open() -> ClipboardHistory {
        let history = ClipboardHistory(context: recorder.context, store: fixture.store, io: board.io, session: { true })
        history.start(live: false)
        return history
    }

    func seeded() async throws -> (ClipboardHistory, UUID, UUID) {
        let history = open()
        history.enable()
        await history.poll()
        board.copy("Fixture text")
        await history.poll()
        let owner = UUID()
        history.search(owner: owner, query: "app:fixture kind:text")
        let row = try #require(history.browser.rows.first)
        return (history, owner, row.id)
    }

    func clean() {
        recorder.tearDown()
        fixture.remove()
    }
}
