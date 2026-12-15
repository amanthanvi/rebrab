//
//  ModuleEventSocketHelpers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// Low-level non-blocking AF_UNIX socket configuration and framed line connection running on a serial queue.
enum ModuleEventSocketOps {
    static func configureNonBlocking(_ fd: Int32) -> Bool {
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) != -1 else { return false }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { return false }
        var one: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, size) == 0 else { return false }
        return true
    }

    static func makeUnixAddress(path: String) -> (sockaddr_un, socklen_t)? {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, !bytes.contains(0), bytes.count + 1 <= ModuleEventSocketPath.maxSunPathLength else {
            return nil
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let offset = MemoryLayout.offset(of: \sockaddr_un.sun_path) ?? 2
        let totalLen = offset + bytes.count + 1
        address.sun_len = UInt8(totalLen)
        withUnsafeMutableBytes(of: &address.sun_path) { dest in
            for (index, byte) in bytes.enumerated() {
                dest[index] = byte
            }
            dest[bytes.count] = 0
        }
        return (address, socklen_t(totalLen))
    }

    static func bindListeningSocket(at path: String, backlog: Int32) -> Int32? {
        guard let (rawAddress, length) = makeUnixAddress(path: path) else { return nil }
        var address = rawAddress
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard configureNonBlocking(fd) else {
            Darwin.close(fd)
            return nil
        }
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, length)
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    static func startListening(on fd: Int32, backlog: Int32) -> Bool {
        Darwin.listen(fd, backlog) == 0
    }

    static func connectNonBlocking(to path: String, timeoutMilliseconds: Int32 = 500) -> Int32? {
        guard let (rawAddress, length) = makeUnixAddress(path: path) else { return nil }
        var address = rawAddress
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard configureNonBlocking(fd) else {
            Darwin.close(fd)
            return nil
        }
        let result = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, length)
            }
        }
        if result == 0 {
            return fd
        }
        guard errno == EINPROGRESS else {
            Darwin.close(fd)
            return nil
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = Darwin.poll(&pfd, 1, timeoutMilliseconds)
        guard ready > 0 else {
            Darwin.close(fd)
            return nil
        }
        var soError: Int32 = 0
        var errorLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &errorLen) == 0, soError == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }
}

/// Closes a socket descriptor strictly after both its read and write dispatch sources finish cancelling.
/// Captured strongly by the cancel handlers (never creating a retain cycle with `ModuleEventConnection`)
/// so dropping the connection object immediately after `close()` can never leak the descriptor.
private final class SocketDescriptorReleaser: @unchecked Sendable {
    private let fd: Int32
    private var remainingSources: Int

    init(fd: Int32, sources: Int = 2) {
        self.fd = fd
        remainingSources = sources
    }

    func sourceCancelled() {
        remainingSources -= 1
        if remainingSources == 0 {
            Darwin.close(fd)
        }
    }
}

/// Policy evaluated right before flushing an ordinary (non-quit-notice) outbound frame,
/// including when `DispatchSourceWrite` resumes pending writes after `EAGAIN`.
enum OutboundWritePolicy {
    case allow
    case dropOrdinaryForQuitDrain
    case closeStale
}

/// Non-blocking line-framed AF_UNIX connection bound strictly to a single serial DispatchQueue.
/// Suspends `DispatchSourceWrite` whenever outbound data is empty and drops stalled peers on cap overflow.
final class ModuleEventConnection: @unchecked Sendable {
    private struct OutboundFrame {
        let data: Data
        let isQuitNotice: Bool
    }

    static let maxOutboundFrames = 64
    static let maxOutboundBytes = 128 * 1024

    let id = UUID()
    private let fd: Int32
    private let queue: DispatchQueue
    private let readSource: DispatchSourceRead
    private let writeSource: DispatchSourceWrite
    private let maxLineBytes: Int
    private let maxOutboundFrames: Int
    private let maxOutboundBytes: Int

    // Mutated strictly on `queue`.
    private var inboundBuffer = Data()
    private var outboundFrames: [OutboundFrame] = []
    private var outboundHeadOffset = 0
    private var outboundQueuedBytes = 0
    private var isWriteResumed = false
    private var isClosed = false
    private var onLine: ((Data) -> Bool)?
    private var onClose: ((UUID) -> Void)?
    private var writeCheck: (() -> OutboundWritePolicy)?

    init(
        fd: Int32,
        queue: DispatchQueue,
        maxLineBytes: Int = ModuleEventFraming.maxLineBytes,
        maxOutboundFrames: Int = ModuleEventConnection.maxOutboundFrames,
        maxOutboundBytes: Int = ModuleEventConnection.maxOutboundBytes,
        writeCheck: (() -> OutboundWritePolicy)? = nil,
        onLine: @escaping (Data) -> Bool,
        onClose: @escaping (UUID) -> Void
    ) {
        self.fd = fd
        self.queue = queue
        self.maxLineBytes = maxLineBytes
        self.maxOutboundFrames = maxOutboundFrames
        self.maxOutboundBytes = maxOutboundBytes
        self.writeCheck = writeCheck
        self.onLine = onLine
        self.onClose = onClose
        readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        writeSource = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        readSource.setEventHandler { [weak self] in self?.handleReadable() }
        writeSource.setEventHandler { [weak self] in self?.flushWrites() }
        let releaser = SocketDescriptorReleaser(fd: fd, sources: 2)
        readSource.setCancelHandler { releaser.sourceCancelled() }
        writeSource.setCancelHandler { releaser.sourceCancelled() }
        readSource.resume()
        // writeSource stays suspended until outbound bytes wait on EAGAIN.
    }

    @discardableResult
    func enqueue(_ frame: Data, isQuitNotice: Bool = false) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isClosed else { return false }
        if !isQuitNotice,
           outboundFrames.count + 1 > maxOutboundFrames || outboundQueuedBytes + frame.count > maxOutboundBytes
        {
            close()
            return false
        }
        outboundFrames.append(OutboundFrame(data: frame, isQuitNotice: isQuitNotice))
        outboundQueuedBytes += frame.count
        flushWrites()
        return !isClosed
    }

    func close() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isClosed else { return }
        isClosed = true
        inboundBuffer.removeAll(keepingCapacity: false)
        outboundFrames.removeAll(keepingCapacity: false)
        outboundHeadOffset = 0
        outboundQueuedBytes = 0
        let closeHandler = onClose
        onLine = nil
        onClose = nil
        writeCheck = nil
        _ = Darwin.shutdown(fd, SHUT_RDWR)
        readSource.cancel()
        if !isWriteResumed {
            writeSource.resume()
            isWriteResumed = true
        }
        writeSource.cancel()
        closeHandler?(id)
    }

    private func handleReadable() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isClosed else { return }
        var scratch = [UInt8](repeating: 0, count: 4096)
        while !isClosed {
            let count = scratch.withUnsafeMutableBytes { buf -> Int in
                guard let base = buf.baseAddress else { return -1 }
                return Darwin.read(fd, base, buf.count)
            }
            if count > 0 {
                let chunk = Data(scratch[0 ..< count])
                if chunk.contains(0) {
                    close()
                    return
                }
                inboundBuffer.append(chunk)
                if !drainLines() { return }
            } else if count == 0 {
                close()
                return
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { return }
                close()
                return
            }
        }
    }

    private func drainLines() -> Bool {
        while let newlineIndex = inboundBuffer.firstIndex(of: 0x0A) {
            let lineLength = newlineIndex - inboundBuffer.startIndex
            if lineLength + 1 > maxLineBytes {
                close()
                return false
            }
            let line = Data(inboundBuffer[inboundBuffer.startIndex ..< newlineIndex])
            inboundBuffer.removeSubrange(inboundBuffer.startIndex ... newlineIndex)
            guard let handler = onLine, handler(line) else {
                close()
                return false
            }
            if isClosed { return false }
        }
        if inboundBuffer.count > maxLineBytes {
            close()
            return false
        }
        return true
    }

    private enum FrameCheckOutcome {
        case write
        case dropped
        case closed
    }

    private func checkNextOutboundFrame(_ frame: OutboundFrame) -> FrameCheckOutcome {
        guard !frame.isQuitNotice, let writeCheck else { return .write }
        switch writeCheck() {
        case .allow:
            return .write
        case .dropOrdinaryForQuitDrain:
            if outboundHeadOffset == 0 {
                outboundQueuedBytes -= frame.data.count
                outboundFrames.removeFirst()
                return .dropped
            }
            return .write
        case .closeStale:
            close()
            return .closed
        }
    }

    private func flushWrites() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isClosed else { return }
        while let current = outboundFrames.first {
            switch checkNextOutboundFrame(current) {
            case .write: break
            case .dropped: continue
            case .closed: return
            }
            let remaining = current.data.count - outboundHeadOffset
            let written = current.data.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: outboundHeadOffset), remaining)
            }
            if written > 0 {
                advanceOutbound(written: written, frameLength: current.data.count)
            } else if written == 0 {
                close()
                return
            } else if !handleWriteError(errno) {
                return
            }
        }
        if isWriteResumed {
            writeSource.suspend()
            isWriteResumed = false
        }
    }

    private func advanceOutbound(written: Int, frameLength: Int) {
        outboundHeadOffset += written
        outboundQueuedBytes -= written
        if outboundHeadOffset >= frameLength {
            outboundFrames.removeFirst()
            outboundHeadOffset = 0
        }
    }

    /// Returns `true` to retry on `EINTR`, `false` once suspended on `EAGAIN` or closed on fatal error.
    private func handleWriteError(_ err: Int32) -> Bool {
        if err == EINTR { return true }
        if err == EAGAIN || err == EWOULDBLOCK {
            if !isWriteResumed {
                writeSource.resume()
                isWriteResumed = true
            }
            return false
        }
        close()
        return false
    }
}
