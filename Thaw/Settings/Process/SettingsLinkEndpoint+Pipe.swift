//
//  SettingsLinkEndpoint+Pipe.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os

/// The endpoint's pipe reader: what libdispatch reads off the descriptor before the main actor sees it.
///
/// Reads coalesce into one buffer under the reader lock. The main actor takes the whole buffer, and any
/// terminal, at each wake, so the work queued ahead of it is bytes, never a count of events.
extension SettingsLinkEndpoint {
    nonisolated struct ReaderState: Sendable {
        /// Bytes read and not yet taken by the consumer.
        var pending = Data()
        var terminal = Terminal.none
        /// Set by `close()`: a read after it is dropped.
        var closed = false
        /// Sticky: neither the consumer's take nor `close()` clears it.
        var overflowed = false
        var sourceCancelled = false
        var disconnectInputOnCancel = false
        var inputClosed = false

        /// Admits one read of `data` against `cap` unread bytes. A closed state drops it. Overflow keeps what
        /// was already buffered, appends nothing, ends the stream with `.overflow` and asks for the input
        /// to be closed once the source is cancelled.
        mutating func admit(_ data: Data, cap: Int) -> Admission {
            guard !closed else { return .dropped }
            guard !overflowed, pending.count + data.count <= cap else {
                overflowed = true
                terminal = .overflow
                disconnectInputOnCancel = true
                return .overflow
            }
            pending.append(data)
            return .admitted
        }

        /// Ends the stream at end of file unless it was closed or had already overflowed.
        mutating func admitEOF() -> Bool {
            guard !closed, !overflowed else { return false }
            terminal = .eof
            return true
        }

        mutating func take() -> (batch: Data, terminal: Terminal) {
            defer {
                pending = Data()
                terminal = .none
            }
            return (pending, terminal)
        }
    }

    nonisolated enum Terminal: Sendable {
        case none, eof, overflow
    }

    nonisolated enum Admission {
        case admitted, overflow, dropped
    }

    enum PipeReadOutcome {
        case data(Data), wouldBlock, eof
    }

    nonisolated static func closeInputIfReady(_ input: FileHandle, state: inout ReaderState) {
        guard state.disconnectInputOnCancel, state.sourceCancelled, !state.inputClosed else { return }
        // The cancellation handler has confirmed that no more reads can use this descriptor.
        // Publish completion after close so callers waiting for EPIPE cannot race it.
        try? input.close()
        state.inputClosed = true
    }

    nonisolated static func readPipeChunk(fd: Int32, estimated: UInt, maximumReadBytes: Int) -> PipeReadOutcome {
        let count = max(1, min(estimated > 0 ? Int(min(estimated, UInt(maximumReadBytes))) : 4096, maximumReadBytes))
        var buffer = [UInt8](repeating: 0, count: count)
        var bytesRead: Int
        repeat {
            bytesRead = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, count) }
        } while bytesRead == -1 && errno == EINTR
        if bytesRead > 0 { return .data(Data(buffer.prefix(bytesRead))) }
        if bytesRead < 0, errno == EAGAIN || errno == EWOULDBLOCK { return .wouldBlock }
        return .eof
    }

    nonisolated static func makeReadSource(
        input: FileHandle,
        readerQueue: DispatchQueue,
        readerState: OSAllocatedUnfairLock<ReaderState>,
        queueCeiling: Int,
        maximumReadBytes: Int,
        wakes: AsyncStream<Void>.Continuation
    ) -> any DispatchSourceRead {
        let fd = input.fileDescriptor
        // libdispatch calls the cancellation handler after its last read and after unregistering the descriptor.
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readerQueue)
        source.setEventHandler {
            switch Self.readPipeChunk(fd: fd, estimated: source.data, maximumReadBytes: maximumReadBytes) {
            case .wouldBlock: return
            case .eof:
                source.cancel()
                if readerState.withLock({ $0.admitEOF() }) { wakes.yield() }
            case let .data(data):
                switch readerState.withLock({ $0.admit(data, cap: queueCeiling) }) {
                case .admitted:
                    wakes.yield()
                case .overflow:
                    source.cancel()
                    wakes.yield()
                case .dropped:
                    return
                }
            }
        }
        source.setCancelHandler {
            readerState.withLock { state in
                state.sourceCancelled = true
                Self.closeInputIfReady(input, state: &state)
            }
        }
        return source
    }
}
