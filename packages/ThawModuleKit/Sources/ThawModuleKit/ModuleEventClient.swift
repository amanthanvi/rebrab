//
//  ModuleEventClient.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Darwin
import Foundation
import os

/// Authenticated AF_UNIX event client for Rebrab modules.
/// Connects off the main actor, verifies the host via `LOCAL_PEERTOKEN` + `AnchoredTeam`,
/// probes every candidate host PID (skipping the `--settings` child), retries initial and post-EOF
/// failures with capped backoff (resetting backoff only after host acceptance), resets sequence
/// numbers per host incarnation, delivers callbacks strictly FIFO on `@MainActor`, and wakes up
/// via `RunningApplicationsWatcher` on module-first launch with zero public notifications.
public final class ModuleEventClient: @unchecked Sendable {
    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Rebrab module",
        category: "ModuleEventClient"
    )

    private let configuration: Configuration
    private let clientIncarnation = UUID()
    private let ioQueue = DispatchQueue(label: "com.amanthanvi.rebrab.module-event-client.io", qos: .userInitiated)
    private let connectQueue = DispatchQueue(label: "com.amanthanvi.rebrab.module-event-client.connect", qos: .userInitiated)

    // Mutated strictly on `ioQueue`.
    private var connection: ModuleEventConnection?
    private var activeIncarnation: HostIncarnation?
    private var lastSequence: UInt64 = 0
    private var quittingIncarnations: Set<HostIncarnation> = []
    private var isStarted = false
    private var isConnecting = false
    private var connectionAccepted = false
    private var retryAttempt = 0
    private var retryTimer: DispatchWorkItem?
    private var acceptConfirmationTimer: DispatchWorkItem?

    // Mutated strictly on `@MainActor`.
    @MainActor private var appWatcher: RunningApplicationsWatcher?

    public enum PauseEvent: Sendable {
        case state(TriggerPauseWire, zen: Bool)
        case acknowledgment(Data, after: UInt64)
        case command(TriggerPauseWire, TriggerControlCommand, issued: Date)
    }

    private let pause = OSAllocatedUnfairLock<TriggerPauseWire?>(initialState: nil)
    private let onPause: (@MainActor @Sendable (PauseEvent) -> Void)?
    private let onConnected: @MainActor @Sendable (HostIncarnation) -> Void
    private let onEvent: @MainActor @Sendable (ModuleHostEvent, HostIncarnation) -> Void
    private let onDisconnected: @MainActor @Sendable (HostIncarnation, Bool) -> Void

    public init(
        configuration: Configuration,
        onPause: (@MainActor @Sendable (PauseEvent) -> Void)? = nil,
        onConnected: @escaping @MainActor @Sendable (HostIncarnation) -> Void = { _ in },
        onEvent: @escaping @MainActor @Sendable (ModuleHostEvent, HostIncarnation) -> Void = { _, _ in },
        onDisconnected: @escaping @MainActor @Sendable (HostIncarnation, Bool) -> Void = { _, _ in }
    ) {
        self.configuration = configuration
        self.onPause = onPause
        self.onConnected = onConnected
        self.onEvent = onEvent
        self.onDisconnected = onDisconnected
    }

    /// Begins connecting off the main actor and starts observing host launches when no fixed PID is set.
    @MainActor
    public func start() {
        ioQueue.async { [weak self] in
            guard let self, !self.isStarted else { return }
            self.isStarted = true
            self.retryAttempt = 0
            self.beginConnectAttemptLocked()
        }
        guard configuration.watchRunningApps, configuration.hostProcessIdentifier == nil, appWatcher == nil else {
            return
        }
        let hostBundleID = configuration.hostBundleIdentifier
        let watcher = RunningApplicationsWatcher { [weak self] launched, _ in
            guard launched.contains(where: { $0.bundleIdentifier == hostBundleID }) else { return }
            self?.notifyHostProcessAppeared()
        }
        watcher.start()
        appWatcher = watcher
    }

    /// Wakes the client immediately (for example when a new host process launches).
    public func notifyHostProcessAppeared() {
        ioQueue.async { [weak self] in
            guard let self, self.isStarted, self.connection == nil else { return }
            self.retryTimer?.cancel()
            self.retryTimer = nil
            self.retryAttempt = 0
            self.beginConnectAttemptLocked()
        }
    }

    /// Sends a narrow client event (such as `cancelEpisode` in PR 1c) on the open authenticated connection.
    public func send(_ event: ModuleClientEvent) {
        ioQueue.async { [weak self] in
            guard let self, let connection = self.connection, let data = ModuleEventFraming.encode(event) else { return }
            _ = connection.enqueue(data)
        }
    }

    @MainActor
    public func stop() {
        appWatcher?.stop()
        appWatcher = nil
        ioQueue.sync {
            isStarted = false
            retryTimer?.cancel()
            retryTimer = nil
            acceptConfirmationTimer?.cancel()
            acceptConfirmationTimer = nil
            connectionAccepted = false
            connection?.close()
            connection = nil
            activeIncarnation = nil
        }
    }

    private func beginConnectAttemptLocked() {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard isStarted, connection == nil, !isConnecting else { return }
        isConnecting = true
        let config = configuration
        let quitting = quittingIncarnations
        connectQueue.async { [weak self] in
            let running = config.runningHosts()
            let (paths, hasLiveHost) = Self.candidateSocketPaths(
                hostBundleIdentifier: config.hostBundleIdentifier,
                hostProcessIdentifier: config.hostProcessIdentifier,
                socketPathHint: config.socketPathHint,
                moduleBundleURL: config.moduleBundleURL,
                applicationSupport: config.applicationSupport,
                temporaryDirectory: config.temporaryDirectory,
                runningHosts: running,
                isPIDAlive: config.isPIDAlive
            )
            let connected = Self.probeCandidates(paths: paths, authenticator: config.authenticator, quitting: quitting)
            self?.ioQueue.async { [weak self] in
                self?.finishConnectAttemptLocked(connected: connected, hasLiveHost: hasLiveHost)
            }
        }
    }

    private static func probeCandidates(
        paths: [String],
        authenticator: HostAuthenticator,
        quitting: Set<HostIncarnation>
    ) -> (fd: Int32, incarnation: HostIncarnation)? {
        for path in paths {
            guard let fd = ModuleEventSocketOps.connectNonBlocking(to: path) else { continue }
            guard let tokenData = AnchoredTeam.auditToken(ofSocket: fd) else {
                Darwin.close(fd)
                continue
            }
            let decision = authenticator(tokenData)
            switch decision {
            case let .allow(incarnation):
                if quitting.contains(incarnation) {
                    Darwin.close(fd)
                    continue
                }
                return (fd, incarnation)
            case .deny:
                Self.log.notice("Module event host refused: \(decision.logToken, privacy: .public)")
                Darwin.close(fd)
            }
        }
        return nil
    }
}

extension ModuleEventClient {
    private func finishConnectAttemptLocked(
        connected: (fd: Int32, incarnation: HostIncarnation)?,
        hasLiveHost: Bool
    ) {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        isConnecting = false
        guard isStarted else {
            if let fd = connected?.fd { Darwin.close(fd) }
            return
        }
        guard let (fd, incarnation) = connected else {
            if hasLiveHost {
                scheduleRetryLocked()
            }
            return
        }
        retryTimer?.cancel()
        retryTimer = nil
        acceptConfirmationTimer?.cancel()
        acceptConfirmationTimer = nil
        connectionAccepted = false
        // Per-connection sequence reset keyed by (hostPID, hostStartTime, hostPIDVersion).
        activeIncarnation = incarnation
        lastSequence = 0

        let conn = ModuleEventConnection(
            fd: fd,
            queue: ioQueue,
            onLine: { [weak self] line in
                self?.handleHostLineLocked(line, incarnation: incarnation) ?? false
            },
            onClose: { [weak self] closedID in
                self?.handleDisconnectedLocked(connectionID: closedID, incarnation: incarnation)
            }
        )
        connection = conn
        conn.start()

        let connID = conn.id
        let confirmWork = DispatchWorkItem { [weak self] in
            guard let self, self.connection?.id == connID else { return }
            self.acceptConfirmationTimer = nil
            self.connectionAccepted = true
            self.retryAttempt = 0
        }
        acceptConfirmationTimer = confirmWork
        ioQueue.asyncAfter(deadline: .now() + configuration.acceptConfirmationSeconds, execute: confirmWork)

        let ready = onPause != nil && configuration.role == .triggers
            ? TriggerPauseWire.encodeReady(for: .triggers, incarnation: clientIncarnation)
            : ModuleEventFraming.encode(.ready(module: configuration.role, incarnation: clientIncarnation))
        guard let ready, conn.enqueue(ready)
        else {
            conn.close()
            return
        }
        let connectedHandler = onConnected
        DispatchQueue.main.async { MainActor.assumeIsolated { connectedHandler(incarnation) } }
    }

    private func handleHostLineLocked(_ line: Data, incarnation: HostIncarnation) -> Bool {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard activeIncarnation == incarnation else { return false }
        guard let event = ModuleEventFraming.decodeHostEvent(from: line) else {
            return receivePause(line, host: incarnation)
        }
        if !connectionAccepted {
            connectionAccepted = true
            acceptConfirmationTimer?.cancel()
            acceptConfirmationTimer = nil
            retryAttempt = 0
        }
        guard event.sequence > lastSequence else {
            return true
        }
        lastSequence = event.sequence
        if case .hostQuitting = event {
            pause.withLock { $0 = nil }
            quittingIncarnations.insert(incarnation)
        }
        let eventHandler = onEvent
        DispatchQueue.main.async { MainActor.assumeIsolated { eventHandler(event, incarnation) } }
        return true
    }

    private func handleDisconnectedLocked(connectionID: UUID, incarnation: HostIncarnation) {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard connection?.id == connectionID, activeIncarnation == incarnation else { return }
        acceptConfirmationTimer?.cancel()
        acceptConfirmationTimer = nil
        pause.withLock { $0 = nil }
        connection = nil
        activeIncarnation = nil
        connectionAccepted = false
        let didHearHostQuitting = quittingIncarnations.contains(incarnation)
        let disconnectHandler = onDisconnected
        DispatchQueue.main.async { MainActor.assumeIsolated { disconnectHandler(incarnation, didHearHostQuitting) } }
        guard isStarted else { return }
        if didHearHostQuitting, configuration.hostProcessIdentifier != nil {
            return
        }
        if !didHearHostQuitting {
            scheduleRetryLocked()
        }
    }

    private func scheduleRetryLocked() {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard isStarted, connection == nil else { return }
        retryTimer?.cancel()
        let index = min(retryAttempt, configuration.backoffDelays.count - 1)
        let delay = configuration.backoffDelays[index]
        retryAttempt += 1
        let work = DispatchWorkItem { [weak self] in
            self?.retryTimer = nil
            self?.beginConnectAttemptLocked()
        }
        retryTimer = work
        ioQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

public extension ModuleEventClient {
    /// Only the socket and epoch that received this state can accept the pair.
    func sendSync(_ wire: TriggerPauseWire, desired: Data, eligibility: Data) {
        ioQueue.async { [weak self] in
            guard let self, self.isCurrent(wire), let connection = self.connection, connection.enqueue(desired) else { return }
            _ = connection.enqueue(eligibility)
        }
    }

    func sendControls(_ controls: TriggerControlState, on wire: TriggerPauseWire) {
        ioQueue.async { [weak self] in
            guard let self, self.isCurrent(wire), let connection = self.connection,
                  let frame = wire.encodeControls(controls) else { return }
            _ = connection.enqueue(frame)
        }
    }

    func isCurrent(_ wire: TriggerPauseWire) -> Bool {
        pause.withLock { $0 == wire }
    }

    private func receivePause(_ line: Data, host: HostIncarnation) -> Bool {
        guard configuration.role == .triggers, let onPause else { return false }
        let event: PauseEvent
        let next: TriggerPauseWire
        if let wire = pause.withLock({ $0 }) {
            if let change = wire.decodeEpoch(from: line, after: lastSequence) {
                lastSequence = change.sequence
                next = change.wire
                event = .state(next, zen: change.zen)
            } else if let packet = wire.decodeCommand(from: line, after: lastSequence) {
                next = wire
                lastSequence = packet.sequence
                event = .command(wire, packet.command, issued: packet.issued)
            } else if let sequence = wire.acknowledgmentSequence(line, after: lastSequence) {
                next = wire
                event = .acknowledgment(line, after: lastSequence)
                lastSequence = sequence
            } else {
                return false
            }
        } else {
            guard let hello = TriggerPauseWire.decodeHello(
                from: line, for: .triggers, incarnation: clientIncarnation, host: host, after: lastSequence
            ) else { return false }
            lastSequence = hello.sequence
            next = hello.wire
            event = .state(next, zen: hello.zen)
        }
        pause.withLock { $0 = next }
        DispatchQueue.main.async { [weak self] in
            // Deliver state transitions in FIFO order with active-profile snapshots, even across a quick
            // off/on cycle. Only a current acknowledgment can start sampling or produce new requests.
            if case .command = event, self?.isCurrent(next) != true { return }
            if case .acknowledgment = event, self?.isCurrent(next) != true { return }
            MainActor.assumeIsolated { onPause(event) }
        }
        return true
    }
}
