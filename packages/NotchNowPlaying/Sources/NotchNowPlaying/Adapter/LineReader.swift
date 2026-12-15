//
//  LineReader.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// Splits one pipe's bytes into lines on a serial queue and closes the pipe at its end.
final class LineReader: @unchecked Sendable {
    struct Policy {
        /// The longest line, in bytes, without its newline.
        var limit: Int
        /// Cut a longer line to the limit; otherwise drop it and report the drop.
        var truncates: Bool
        /// Deliver bytes after the last newline at the end of the pipe.
        var deliversTail: Bool
    }

    // Touched only on the reader's queue.
    private var pending = Data()
    private var overflowed = false
    private var buffer = [UInt8](repeating: 0, count: 64 << 10)
    private let policy: Policy
    private let deliver: @Sendable (Data) -> Void
    private let dropped: @Sendable () -> Void

    private init(policy: Policy, deliver: @escaping @Sendable (Data) -> Void, dropped: @escaping @Sendable () -> Void) {
        self.policy = policy
        self.deliver = deliver
        self.dropped = dropped
    }

    /// Reads `fd` until its end, then closes it and calls `finished`.
    static func start(
        fd: Int32,
        queue: DispatchQueue,
        policy: Policy,
        deliver: @escaping @Sendable (Data) -> Void,
        dropped: @escaping @Sendable () -> Void,
        finished: @escaping @Sendable () -> Void
    ) {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let reader = LineReader(policy: policy, deliver: deliver, dropped: dropped)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            if !reader.drain(fd) {
                source.cancel()
            }
        }
        source.setCancelHandler {
            close(fd)
            finished()
        }
        source.resume()
    }

    /// Reads what is there. False at the end of the pipe or on an error.
    private func drain(_ fd: Int32) -> Bool {
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
            append(buffer[0 ..< count])
            return true
        }
        if count < 0, errno == EAGAIN || errno == EINTR {
            return true
        }
        if policy.deliversTail, !pending.isEmpty || overflowed {
            endLine()
        }
        pending = Data()
        return false
    }

    private func append(_ bytes: ArraySlice<UInt8>) {
        var start = bytes.startIndex
        while let newline = bytes[start...].firstIndex(of: 0x0A) {
            take(bytes[start ..< newline])
            endLine()
            start = newline + 1
        }
        take(bytes[start...])
    }

    private func take(_ bytes: ArraySlice<UInt8>) {
        guard !overflowed else { return }
        let room = policy.limit - pending.count
        if bytes.count <= room {
            pending.append(contentsOf: bytes)
            return
        }
        overflowed = true
        if policy.truncates {
            pending.append(contentsOf: bytes.prefix(room))
        } else {
            pending = Data()
        }
    }

    private func endLine() {
        if overflowed, !policy.truncates {
            dropped()
        } else {
            deliver(pending)
        }
        pending = Data()
        overflowed = false
    }
}
