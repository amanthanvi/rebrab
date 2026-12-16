//
//  AgentListener.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Darwin
import Foundation

/// Every descriptor, source and buffer belongs to queue. Start and stop are
/// ordered there too, including when the module is toggled twice in quick succession.
final class AgentListener: @unchecked Sendable {
    enum Update: Sendable {
        case listening
        case failed
        case signals([AgentSignal])
    }

    // A quick off/on can create a second instance before the first has unlinked its node.
    private static let transport = DispatchQueue(label: "Rebrab.Agents.listener", qos: .utility)
    private var queue: DispatchQueue { Self.transport }
    private let socket: AgentSocket
    private let update: @MainActor @Sendable (Update) -> Void
    private var acceptor: DispatchSourceRead?
    private var node: stat?
    private var peers: [Int32: DispatchSourceRead] = [:]
    private var buffers: [Int32: Data] = [:]
    private var pending: [AgentSignal] = []
    private var delivering = false

    init(socket: AgentSocket, update: @escaping @MainActor @Sendable (Update) -> Void) {
        self.socket = socket
        self.update = update
    }

    func start() {
        queue.async { [self] in
            do {
                try bind()
                DispatchQueue.main.async { [update] in update(.listening) }
            } catch {
                DispatchQueue.main.async { [update] in update(.failed) }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            for peer in Array(peers.keys) {
                finish(peer)
            }
            acceptor?.cancel()
            acceptor = nil
            if let node { socket.unlinkIfUnchanged(node) }
            node = nil
            pending.removeAll()
        }
    }

    private func bind() throws {
        guard mkdir(socket.directory, 0o700) == 0 || errno == EEXIST,
              socket.privateDirectory else { throw POSIXError(.EACCES) }
        if let old = socket.node {
            try clearStaleNode(old)
        }
        let fd = try socket.open(listening: true)
        guard chmod(socket.path, 0o600) == 0, let bound = socket.node, listen(fd, 16) == 0 else {
            close(fd)
            throw POSIXError(.EIO)
        }
        node = bound
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.acceptPeer(fd) }
        acceptor = source
        source.resume()
    }

    private func clearStaleNode(_ old: stat) throws {
        for attempt in 0 ..< 3 {
            if attempt > 0 { usleep(50000) }
            do {
                let live = try socket.open(listening: false)
                close(live)
                throw POSIXError(.EADDRINUSE)
            } catch let error as POSIXError where error.code == .ECONNREFUSED {
                continue
            }
        }
        socket.unlinkIfUnchanged(old)
    }

    private func acceptPeer(_ fd: Int32) {
        guard acceptor != nil, peers.count < 4 else { return }
        let peer = accept(fd, nil, nil)
        guard peer >= 0 else { return }
        // Darwin rejects SO_NOSIGPIPE after the sender exits, even when a complete
        // message is buffered. The app never writes to an accepted connection.
        guard AgentSocket.prepare(peer, willWrite: false), AgentSocket.sameUser(peer) else {
            close(peer)
            return
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: peer, queue: queue)
        source.setCancelHandler { close(peer) }
        source.setEventHandler { [weak self] in self?.readPeer(peer) }
        peers[peer] = source
        if peers.count == 4 { acceptor?.suspend() }
        source.resume()
        // Hold the source identity so a reused descriptor never inherits an old deadline.
        queue.asyncAfter(deadline: .now() + .milliseconds(450)) { [weak self] in
            guard let self, let current = peers[peer], current as AnyObject === source as AnyObject else { return }
            finish(peer)
        }
    }

    private func finish(_ peer: Int32) {
        if peers.count == 4 { acceptor?.resume() }
        peers.removeValue(forKey: peer)?.cancel()
        buffers[peer] = nil
    }

    private func readPeer(_ peer: Int32) {
        guard peers[peer] != nil else { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = read(peer, &bytes, bytes.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0, (buffers[peer]?.count ?? 0) + count <= 16384 else {
            finish(peer)
            return
        }
        buffers[peer, default: Data()].append(contentsOf: bytes.prefix(count))
        guard let data = buffers[peer], data.contains(10) else { return }
        finish(peer)
        guard data.last == 10, !data.dropLast().contains(10), let message = AgentSignal.decode(data) else { return }
        if message.event == .request, pending.last == message { return }
        if pending.count == 64 { pending.removeFirst() }
        pending.append(message)
        flush()
    }

    /// Bound the main-actor queue even if a same-user process floods the listener.
    private func flush() {
        guard !delivering, !pending.isEmpty else { return }
        delivering = true
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            update(.signals(batch))
            queue.async { [weak self] in
                self?.delivering = false
                self?.flush()
            }
        }
    }
}
