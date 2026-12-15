//
//  ModuleEventServer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import os

/// Authenticated per-host AF_UNIX event server running all socket I/O on a dedicated serial non-blocking
/// queue and running `SecCodeCheckValidity` on a separate background auth queue so cold signature checks
/// never stall `hostQuitting` writes.
public final class ModuleEventServer: @unchecked Sendable {
    struct PendingSlot {
        let id: UUID
        let acceptedEpoch: [ModuleIdentifier: Int]
        var fd: Int32?
        var connection: ModuleEventConnection?
        var authenticatedPeer: AuthenticatedPeer?
        let timeout: DispatchWorkItem
    }

    struct ActivePeer {
        let key: PeerProcessKey
        let enrollmentGeneration: ModuleEnrollmentGeneration
        let connection: ModuleEventConnection
        let incarnation: UUID
    }

    struct StateSnapshot {
        var socketPath: String?
        var isListening = false
        var isUnavailable = false
        var bindAttemptCount = 0
    }

    static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Rebrab",
        category: "ModuleEventServer"
    )

    let configuration: Configuration
    let ioQueue = DispatchQueue(label: "com.amanthanvi.rebrab.module-event-server.io", qos: .userInitiated)
    let authQueue = DispatchQueue(
        label: "com.amanthanvi.rebrab.module-event-server.auth",
        qos: .userInitiated,
        attributes: .concurrent
    )
    let stateLock = OSAllocatedUnfairLock(initialState: StateSnapshot())

    // Mutated strictly on `ioQueue`.
    var directory: ModuleEventDirectory?
    var listenFD: Int32 = -1
    var acceptSource: DispatchSourceRead?
    var pending: [UUID: PendingSlot] = [:]
    var activePeers: [ModuleIdentifier: ActivePeer] = [:]
    var roleEpoch: [ModuleIdentifier: Int] = [:]
    var bindRetryIndex = 0
    var bindRetryTimer: DispatchWorkItem?
    var nextSequence: UInt64 = 0
    var isStopped = false
    var isQuitting = false

    let onPeerReady: @MainActor @Sendable (ModuleIdentifier, PeerProcessKey, UUID) -> Void
    let onPeerDisconnected: @MainActor @Sendable (ModuleIdentifier, PeerProcessKey) -> Void
    let triggerChannel: TriggerChannel?
    let currentTrigger = OSAllocatedUnfairLock<TriggerPeer?>(initialState: nil)
    let onCancelEpisode: @MainActor @Sendable (String) -> Void

    public init(
        configuration: Configuration,
        onPeerReady: @escaping @MainActor @Sendable (ModuleIdentifier, PeerProcessKey, UUID) -> Void = { _, _, _ in },
        onPeerDisconnected: @escaping @MainActor @Sendable (ModuleIdentifier, PeerProcessKey) -> Void = { _, _ in },
        triggerChannel: TriggerChannel? = nil,
        onCancelEpisode: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.configuration = configuration
        self.onPeerReady = onPeerReady
        self.onPeerDisconnected = onPeerDisconnected
        self.triggerChannel = triggerChannel
        self.onCancelEpisode = onCancelEpisode
    }

    public var socketPath: String? {
        stateLock.withLock { $0.socketPath }
    }

    public var isListening: Bool {
        stateLock.withLock { $0.isListening }
    }

    public var isUnavailable: Bool {
        stateLock.withLock { $0.isUnavailable }
    }

    /// Number of bind attempts executed by this server (internal for verifying the S3 bounded retry cap).
    var bindAttemptCount: Int {
        stateLock.withLock { $0.bindAttemptCount }
    }

    /// Begins binding and listening asynchronously on `ioQueue` so callers on `@MainActor`
    /// never wait on directory/socket filesystem I/O (Sol N6).
    public func startAsync() {
        ioQueue.async { [weak self] in
            guard let self, !self.isStopped, !self.isQuitting else { return }
            self.bindRetryIndex = 0
            self.cancelBindRetryLocked()
            if !self.bindAndListenLocked() {
                self.scheduleNextBindRetryLocked()
            }
        }
    }

    /// Opens and verifies the Run directory, sweeps dead sockets, binds and secures (`0600`) the socket,
    /// and begins accepting connections. On initial failure, schedules one bounded retry pass using
    /// `configuration.bindRetryDelays` before marking `isUnavailable = true`.
    @discardableResult
    public func start() -> Bool {
        ioQueue.sync {
            bindRetryIndex = 0
            cancelBindRetryLocked()
            if bindAndListenLocked() { return true }
            scheduleNextBindRetryLocked()
            return false
        }
    }

    /// Re-verifies `(st_dev, st_ino)` off the main actor before launching or restarting a module;
    /// rebinds if missing or replaced unless stopped, quitting, permanently unavailable, or a bounded
    /// bind-retry timer is already pending (Sol S3 bind cap).
    @discardableResult
    public func ensureSocketIntact() async -> Bool {
        await withCheckedContinuation { continuation in
            ioQueue.async { [weak self] in
                guard let self, !self.isStopped, !self.isQuitting else {
                    continuation.resume(returning: false)
                    return
                }
                if let directory = self.directory, self.listenFD >= 0, directory.isBoundSocketIntact() {
                    continuation.resume(returning: true)
                    return
                }
                if self.stateLock.withLock({ $0.isUnavailable }) || self.bindRetryTimer != nil {
                    continuation.resume(returning: false)
                    return
                }
                self.tearDownListenerLocked(unlinkSocket: true)
                let bound = self.bindAndListenLocked()
                if !bound {
                    self.scheduleNextBindRetryLocked()
                }
                continuation.resume(returning: bound)
            }
        }
    }

    /// Sends one event to the authenticated peer for `role` (non-blocking, off main actor),
    /// rechecking the module's current enrollment status before enqueueing any byte.
    /// During host quit draining, drops the ordinary event without closing the connection so a
    /// `broadcastHostQuitting` queued right behind it still reaches the live peer (Sol 3 / Opus N-3).
    public func send(to role: ModuleIdentifier, _ makeEvent: @escaping @Sendable (UInt64) -> ModuleHostEvent) {
        ioQueue.async { [weak self] in
            guard let self, !self.isStopped, !self.isQuitting, let peer = self.activePeers[role] else { return }
            switch self.enrollmentWritePolicy(role: role, expected: peer.enrollmentGeneration) {
            case .allow:
                break
            case .dropOrdinaryForQuitDrain:
                return
            case .closeStale:
                peer.connection.close()
                return
            }
            self.nextSequence += 1
            let event = makeEvent(self.nextSequence)
            guard let data = ModuleEventFraming.encode(event) else { return }
            _ = peer.connection.enqueue(data, isQuitNotice: false)
        }
    }

    /// Sends `hostQuitting` non-blockingly to every authenticated connected module, stops admitting new peers,
    /// and invokes `onBroadcastQueued` after the notice is queued (so the host can publish an empty
    /// enrollment map without closing live peers ahead of the broadcast).
    public func broadcastHostQuitting(onBroadcastQueued: (@Sendable () -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self, !self.isStopped, !self.isQuitting else {
                onBroadcastQueued?()
                return
            }
            var eligiblePeers: [ActivePeer] = []
            var stalePeers: [ActivePeer] = []
            for peer in self.activePeers.values {
                if self.enrollmentWritePolicy(role: peer.key.role, expected: peer.enrollmentGeneration) != .closeStale {
                    eligiblePeers.append(peer)
                } else {
                    stalePeers.append(peer)
                }
            }
            self.isQuitting = true
            self.cancelBindRetryLocked()
            self.closeAllPendingLocked()
            for peer in stalePeers {
                peer.connection.close()
            }
            if !eligiblePeers.isEmpty {
                self.nextSequence += 1
                let event = ModuleHostEvent.hostQuitting(sequence: self.nextSequence)
                if let data = ModuleEventFraming.encode(event) {
                    for peer in eligiblePeers {
                        _ = peer.connection.enqueue(data, isQuitNotice: true)
                    }
                }
            }
            onBroadcastQueued?()
        }
    }

    /// Closes any active AND pending connections for `role` without sending `hostQuitting`,
    /// bumping `roleEpoch` so in-flight authentications for `role` cannot finish enrolling.
    /// Closing via `peer.connection.close()` removes `activePeers[role]` and fires `onPeerDisconnected` (Opus N-5).
    public func disconnect(module role: ModuleIdentifier) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.roleEpoch[role, default: 0] += 1
            if let peer = self.activePeers[role] {
                peer.connection.close()
            }
            let matchingPending = self.pending.values
                .filter { $0.authenticatedPeer?.role == role }
                .map(\.id)
            for slotID in matchingPending {
                self.closePendingSlotLocked(slotID)
            }
        }
    }

    /// Stops accepting, closes all connections, and unlinks the bound socket only if `(dev, ino)` still matches.
    public func stop() {
        ioQueue.sync {
            guard !isStopped else { return }
            isStopped = true
            cancelBindRetryLocked()
            closeAllPendingLocked()
            let peers = Array(activePeers.values)
            currentTrigger.withLock { $0 = nil }
            activePeers.removeAll()
            for peer in peers {
                peer.connection.close()
            }
            tearDownListenerLocked(unlinkSocket: true)
            updateSnapshotLocked(unavailable: false)
        }
    }
}

extension ModuleEventServer {
    func bindAndListenLocked() -> Bool {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard !isStopped, !isQuitting else { return false }
        if listenFD >= 0, directory?.isBoundSocketIntact() == true { return true }
        stateLock.withLock { $0.bindAttemptCount += 1 }
        tearDownListenerLocked(unlinkSocket: false)

        guard let dir = ModuleEventDirectory.openVerified(
            hostBundleIdentifier: configuration.hostBundleIdentifier,
            hostPID: configuration.hostPID,
            applicationSupport: configuration.applicationSupport,
            temporaryDirectory: configuration.temporaryDirectory
        ) else {
            Self.log.error("Module event socket directory verification failed")
            return false
        }
        _ = dir.sweepDeadSockets(ownPID: configuration.hostPID)
        guard dir.prepareForBind(),
              let fd = ModuleEventSocketOps.bindListeningSocket(
                  at: dir.socketPath,
                  backlog: configuration.listenBacklog
              )
        else {
            Self.log.error("Module event socket bind failed (errno=\(errno, privacy: .public))")
            dir.closeDescriptor()
            return false
        }
        guard dir.secureBoundSocket() != nil,
              ModuleEventSocketOps.startListening(on: fd, backlog: configuration.listenBacklog)
        else {
            Self.log.error("Module event socket chmod/listen failed (errno=\(errno, privacy: .public))")
            Darwin.close(fd)
            _ = dir.unlinkBoundSocket()
            dir.closeDescriptor()
            return false
        }
        directory = dir
        listenFD = fd
        cancelBindRetryLocked()
        bindRetryIndex = 0
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in self?.acceptPendingConnectionsLocked() }
        source.setCancelHandler { Darwin.close(fd) }
        acceptSource = source
        source.resume()
        updateSnapshotLocked(unavailable: false)
        return true
    }

    func scheduleNextBindRetryLocked() {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard !isStopped, !isQuitting, listenFD < 0 else { return }
        guard bindRetryIndex < configuration.bindRetryDelays.count else {
            cancelBindRetryLocked()
            updateSnapshotLocked(unavailable: true)
            Self.log.error("Module event socket unavailable after \(self.configuration.bindRetryDelays.count, privacy: .public) bind retries")
            return
        }
        let delay = configuration.bindRetryDelays[bindRetryIndex]
        bindRetryIndex += 1
        cancelBindRetryLocked()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.bindRetryTimer = nil
            guard !self.isStopped, !self.isQuitting, self.listenFD < 0 else { return }
            if !self.bindAndListenLocked() {
                self.scheduleNextBindRetryLocked()
            }
        }
        bindRetryTimer = work
        ioQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancelBindRetryLocked() {
        bindRetryTimer?.cancel()
        bindRetryTimer = nil
    }

    func tearDownListenerLocked(unlinkSocket: Bool) {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        if let source = acceptSource {
            acceptSource = nil
            listenFD = -1
            source.cancel()
        } else if listenFD >= 0 {
            Darwin.close(listenFD)
            listenFD = -1
        }
        if let dir = directory {
            if unlinkSocket { _ = dir.unlinkBoundSocket() }
            dir.closeDescriptor()
            directory = nil
        }
        updateSnapshotLocked(unavailable: stateLock.withLock { $0.isUnavailable })
    }

    func updateSnapshotLocked(unavailable: Bool) {
        let path = directory?.socketPath
        let listening = !isStopped && listenFD >= 0
        stateLock.withLock {
            $0.socketPath = path
            $0.isListening = listening
            $0.isUnavailable = unavailable && !listening
        }
    }
}
