//
//  SettingsLinkEndpoint.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import Combine
import Foundation
import os
import Synchronization

/// One end of the pipe between the app and its settings process. It also tells the other end
/// when this process writes settings, except while it reads the other end's.
@MainActor
final class SettingsLinkEndpoint {
    /// The message ceiling, 64 MiB before the terminating newline (`SettingsLinkMessage.maximumLineBytes`).
    static nonisolated let maximumLineBytes = SettingsLinkMessage.maximumLineBytes
    /// Bounds unread pipe bytes buffered ahead of the main-actor consumer.
    static nonisolated let maximumQueuedInputBytes = 128 * 1024 * 1024
    /// The most one read takes off the pipe.
    static nonisolated let maximumReadBytes = 65536

    typealias SleepUntil = @MainActor (ContinuousClock.Instant) async throws -> Void

    private let input: FileHandle
    private let output: FileHandle
    /// The largest frame, before its newline, this end reads or writes.
    let maximumLineBytes: Int
    private let maximumQueuedInputBytes: Int
    private let maximumReadBytes: Int
    private let disconnectsPipesOnForcedClose: Bool
    private let now: @MainActor () -> ContinuousClock.Instant
    private let sleepUntil: SleepUntil
    private let beforeDrainTimeoutStart: (@MainActor () async -> Void)?
    /// Test hook run inside `close(disconnectPipes:)` after the disconnect decision and before closing handles.
    var onBeforeCloseHandles: (@MainActor () -> Void)?
    private let readerQueue = DispatchQueue(label: "com.amanthanvi.rebrab.settings-link.reader")
    private let readerState = OSAllocatedUnfairLock(initialState: ReaderState())
    private let readSource = OSAllocatedUnfairLock<(any DispatchSourceRead)?>(initialState: nil)
    private var unreadLine = Data()
    private var discardingOversizedLine = false
    private var defaultsObserver: AnyCancellable?
    private nonisolated final class ReloadState: Sendable {
        let active = Mutex(false)
    }

    private let reloadState = ReloadState()
    private var isClosed = false
    private(set) var isSendingClosed = false
    private var isInputFinished = false
    private(set) var isDraining = false
    private var drainDeadline: ContinuousClock.Instant?
    private var drainWaiters = [CheckedContinuation<Void, Never>]()
    private let wakes: AsyncStream<Void>.Continuation

    var isOpen: Bool { !isClosed }

    /// Synchronously reflects queue overflow the moment the background reader detects it.
    var didOverflow: Bool {
        readerState.withLock { $0.overflowed }
    }

    /// Bytes currently queued between the background reader and the main-actor consumer.
    var queuedInputByteCount: Int {
        readerState.withLock { $0.pending.count }
    }

    /// True while the reader holds an end of stream, end of file or overflow, that the consumer hasn't taken.
    var hasQueuedTerminal: Bool {
        readerState.withLock { $0.terminal != .none }
    }

    /// True once `close()` has told the reader to drop what it reads.
    var isReaderClosed: Bool {
        readerState.withLock { $0.closed }
    }

    /// True once the input read handle has been closed after its read source finished cancelling.
    var isInputClosed: Bool {
        readerState.withLock { $0.inputClosed }
    }

    /// True only while this endpoint is open, still able to send replies, not draining, and not overflowed.
    var acceptsRequests: Bool {
        !isClosed && !isSendingClosed && !isDraining && !didOverflow
    }

    private let onMessage: @MainActor (SettingsLinkMessage) -> Void
    private let onClose: @MainActor () -> Void
    /// Runs after the first write that fails, once sending has stopped; no later write reaches the pipe (#428).
    private let onSendFailure: (@MainActor () -> Void)?

    /// Calls onMessage for each message read, and onClose once the other end closes the pipe or input overflows.
    /// Callers injecting a custom `now` clock must also inject a matching `sleepUntil` sleeper.
    init(
        input: FileHandle,
        output: FileHandle,
        maximumLineBytes: Int = SettingsLinkEndpoint.maximumLineBytes,
        maximumQueuedInputBytes: Int = SettingsLinkEndpoint.maximumQueuedInputBytes,
        maximumReadBytes: Int = SettingsLinkEndpoint.maximumReadBytes,
        disconnectsPipesOnForcedClose: Bool = false,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        sleepUntil: @escaping SleepUntil = { try await Task.sleep(until: $0, clock: .continuous) },
        beforeDrainTimeoutStart: (@MainActor () async -> Void)? = nil,
        onSendFailure: (@MainActor () -> Void)? = nil,
        onMessage: @escaping @MainActor (SettingsLinkMessage) -> Void,
        onClose: @escaping @MainActor () -> Void = {
            // Most ends have nothing to do when the other end goes.
        }
    ) {
        precondition(maximumLineBytes >= SettingsLinkMessage.minimumLineBytes, "a line limit must fit the fixed failure replies")
        self.input = input
        self.output = output
        self.maximumLineBytes = maximumLineBytes
        precondition(maximumReadBytes >= 1, "a read must take at least one byte")
        self.maximumQueuedInputBytes = maximumQueuedInputBytes
        self.maximumReadBytes = maximumReadBytes
        self.disconnectsPipesOnForcedClose = disconnectsPipesOnForcedClose
        self.now = now
        self.sleepUntil = sleepUntil
        self.beforeDrainTimeoutStart = beforeDrainTimeoutStart
        self.onMessage = onMessage
        self.onClose = onClose
        self.onSendFailure = onSendFailure
        let (stream, wakes) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.wakes = wakes
        // A write after the other end has gone then fails with EPIPE instead of killing this process.
        _ = fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1)
        startReading(stream: stream, wakes: wakes)
        // Filter where defaults publishes, before the main-queue hop can outlive the reload. `reloading` runs on the main
        // thread without suspending, so only a main-thread write during it is the reload's own; a write another thread
        // makes during the reload is still sent to the other end.
        defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .filter { @Sendable [reloadState] _ in !(Thread.isMainThread && reloadState.active.withLock { $0 }) }
            .receive(on: DispatchQueue.main)
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.send(.settingsChanged) }
    }

    deinit {
        wakes.finish()
        readSource.withLock { current -> (any DispatchSourceRead)? in
            defer { current = nil }
            return current
        }?.cancel()
    }

    /// Takes everything the reader has buffered and handles it: the bytes first, then how the stream ended.
    /// A wake with nothing to take reads no clock, since its bytes went with an earlier wake.
    private func consumeIncoming() {
        let (batch, terminal) = readerState.withLock { $0.take() }
        if !batch.isEmpty {
            if hasExceededDrainDeadline() {
                closeForDeadline()
                return
            }
            processIncoming(batch)
            guard !isClosed else { return }
            if hasExceededDrainDeadline() {
                closeForDeadline()
                return
            }
        }
        switch terminal {
        case .none:
            break
        case .eof:
            close()
            onClose()
        case .overflow:
            close(disconnectPipes: disconnectsPipesOnForcedClose)
            onClose()
        }
    }

    private func closeForDeadline() {
        close(disconnectPipes: disconnectsPipesOnForcedClose)
    }

    private func hasExceededDrainDeadline() -> Bool {
        guard let drainDeadline else { return false }
        return now() >= drainDeadline
    }

    /// A failed write means the other end has gone, so nothing more is sent; incoming reads keep draining to EOF.
    func send(_ message: SettingsLinkMessage) {
        _ = sendChecked(message)
    }

    /// Sends message and reports whether it was written: false once sending has stopped or the write failed.
    func sendChecked(_ message: SettingsLinkMessage) -> Bool {
        sendResult(message) == .sent
    }

    /// Writes an already-encoded frame after checking the budget for this link (#425).
    func writeLine(_ line: Data) -> Bool {
        guard !isClosed, !isSendingClosed, !didOverflow, SettingsLinkMessage.fits(line, maximumLineBytes: maximumLineBytes) else {
            return false
        }
        do {
            try output.write(contentsOf: line)
            return true
        } catch {
            stopSending()
            onSendFailure?()
            return false
        }
    }

    /// Stops outbound sends and defaults observation while keeping incoming pipe reads open to drain.
    func stopSending() {
        isSendingClosed = true
        defaultsObserver = nil
    }

    /// Marks this endpoint draining and anchors its absolute deadline synchronously before queued reads run.
    func beginDrain(timeout: Duration? = nil) {
        isDraining = true
        stopSending()
        if let timeout {
            let deadline = now() + timeout
            drainDeadline = drainDeadline.map { min($0, deadline) } ?? deadline
        }
    }

    /// Drains queued incoming messages through EOF, or closes at the absolute drain deadline if the pipe stays open.
    func drainInput(timeout: Duration = .milliseconds(500)) async {
        beginDrain(timeout: timeout)
        guard !isInputFinished else { return }
        let deadline = drainDeadline ?? (now() + timeout)
        if hasExceededDrainDeadline() {
            closeForDeadline()
            return
        }
        let timeoutTask = Task { @MainActor [weak self] in
            if let beforeDrainTimeoutStart = self?.beforeDrainTimeoutStart {
                await beforeDrainTimeoutStart()
            }
            while let self, !isInputFinished {
                if now() >= deadline {
                    closeForDeadline()
                    return
                }
                do {
                    try await sleepUntil(deadline)
                } catch {
                    return
                }
                if now() >= deadline {
                    closeForDeadline()
                    return
                }
            }
        }
        await withCheckedContinuation { continuation in
            if isInputFinished {
                continuation.resume()
            } else {
                drainWaiters.append(continuation)
            }
        }
        timeoutTask.cancel()
    }

    /// Runs body without telling the other end about the settings it writes.
    func reloading<Value>(_ body: () -> Value) -> Value {
        let wasReloading = reloadState.active.withLock { active in
            let previous = active
            active = true
            return previous
        }
        defer { reloadState.active.withLock { $0 = wasReloading } }
        return body()
    }

    func close(disconnectPipes: Bool = false) {
        let shouldDisconnect = disconnectPipes
        if !isClosed, let hook = onBeforeCloseHandles {
            onBeforeCloseHandles = nil
            hook()
        }
        isClosed = true
        isSendingClosed = true
        isInputFinished = true
        drainDeadline = nil
        unreadLine.removeAll(keepingCapacity: false)
        discardingOversizedLine = false
        readerState.withLock { state in
            state.closed = true
            state.pending = Data()
            state.terminal = .none
        }
        stopReading(closeInput: shouldDisconnect)
        if shouldDisconnect {
            try? output.close()
        }
        wakes.finish()
        defaultsObserver = nil
        let waiters = drainWaiters
        drainWaiters = []
        waiters.forEach { $0.resume() }
    }
}

extension SettingsLinkEndpoint {
    /// Bytes of a line read so far that hasn't ended yet.
    var bufferedLineByteCount: Int { unreadLine.count }

    /// Stops reading and optionally closes the handle after libdispatch stops using its descriptor.
    func stopReading(closeInput: Bool = false) {
        readerState.withLock { state in
            if closeInput { state.disconnectInputOnCancel = true }
            Self.closeInputIfReady(input, state: &state)
        }
        readSource.withLock { current -> (any DispatchSourceRead)? in
            defer { current = nil }
            return current
        }?.cancel()
    }
}

extension SettingsLinkEndpoint {
    private func startReading(stream: AsyncStream<Void>, wakes: AsyncStream<Void>.Continuation) {
        let source = Self.makeReadSource(
            input: input,
            readerQueue: readerQueue,
            readerState: readerState,
            queueCeiling: maximumQueuedInputBytes,
            maximumReadBytes: maximumReadBytes,
            wakes: wakes
        )
        readSource.withLock { $0 = source }
        source.resume()
        Task { @MainActor [weak self] in
            for await _ in stream {
                guard let self, !isClosed else { return }
                consumeIncoming()
                guard !isClosed else { return }
            }
        }
    }

    /// Decodes and delivers complete lines one at a time, checking the drain deadline before each next frame
    /// so a terminal frame already decoded in time is never discarded. Lines past `maximumLineBytes` are
    /// discarded through their terminating newline without decoding.
    private func processIncoming(_ data: Data) {
        var cursor = data.startIndex
        while cursor < data.endIndex {
            guard !isClosed else { return }
            if hasExceededDrainDeadline() {
                closeForDeadline()
                return
            }
            let newline = data[cursor...].firstIndex(of: 0x0A)
            if discardingOversizedLine {
                guard let newline else { return }
                discardingOversizedLine = false
                cursor = data.index(after: newline)
                continue
            }
            let end = newline ?? data.endIndex
            let pieceLength = data.distance(from: cursor, to: end)
            if unreadLine.count + pieceLength > maximumLineBytes {
                unreadLine.removeAll(keepingCapacity: false)
                if let newline {
                    cursor = data.index(after: newline)
                    continue
                }
                discardingOversizedLine = true
                return
            }
            unreadLine.append(data[cursor ..< end])
            guard let newline else { return }
            let line = unreadLine
            unreadLine = Data()
            cursor = data.index(after: newline)
            if let message = SettingsLinkMessage(line: line) {
                onMessage(message)
            }
        }
    }
}
