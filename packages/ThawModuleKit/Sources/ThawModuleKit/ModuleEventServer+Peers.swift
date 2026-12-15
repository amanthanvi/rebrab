//
//  ModuleEventServer+Peers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

extension ModuleEventServer {
    func enrollmentWritePolicy(role: ModuleIdentifier, expected: ModuleEnrollmentGeneration) -> OutboundWritePolicy {
        if isQuitting {
            return .dropOrdinaryForQuitDrain
        }
        guard let check = configuration.currentEnrollmentStatus else { return .allow }
        switch check(role) {
        case let .active(current) where current == expected:
            return .allow
        case let .quittingDrain(current) where current == expected:
            return .dropOrdinaryForQuitDrain
        default:
            return .closeStale
        }
    }

    func isEnrollmentActive(role: ModuleIdentifier, expected: ModuleEnrollmentGeneration) -> Bool {
        enrollmentWritePolicy(role: role, expected: expected) == .allow
    }

    func acceptPendingConnectionsLocked() {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard !isStopped, !isQuitting, listenFD >= 0 else { return }
        while true {
            var addr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &len)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }
            admitAcceptedSocketLocked(clientFD)
        }
    }

    func admitAcceptedSocketLocked(_ clientFD: Int32) {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard !isStopped, !isQuitting, pending.count < configuration.maxPendingConnections else {
            Darwin.close(clientFD)
            return
        }
        guard ModuleEventSocketOps.configureNonBlocking(clientFD),
              let tokenData = AnchoredTeam.auditToken(ofSocket: clientFD)
        else {
            Darwin.close(clientFD)
            return
        }
        let slotID = UUID()
        let timeout = DispatchWorkItem { [weak self] in
            self?.closePendingSlotLocked(slotID)
        }
        pending[slotID] = PendingSlot(
            id: slotID,
            acceptedEpoch: roleEpoch,
            fd: clientFD,
            connection: nil,
            authenticatedPeer: nil,
            timeout: timeout
        )
        ioQueue.asyncAfter(deadline: .now() + configuration.handshakeTimeoutSeconds, execute: timeout)

        let authenticator = configuration.authenticator
        authQueue.async { [weak self] in
            Task { [weak self] in
                let outcome = await authenticator(tokenData)
                self?.ioQueue.async { [weak self] in
                    self?.finishAuthenticationLocked(slotID: slotID, outcome: outcome)
                }
            }
        }
    }

    func finishAuthenticationLocked(slotID: UUID, outcome: PeerAuthOutcome) {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        guard var slot = pending[slotID], let fd = slot.fd else { return }
        guard !isStopped, !isQuitting else {
            closePendingSlotLocked(slotID)
            return
        }
        switch outcome {
        case .deny:
            Self.log.notice("Module event peer refused: \(outcome.logToken, privacy: .public)")
            closePendingSlotLocked(slotID)
        case let .allow(peer):
            let accepted = slot.acceptedEpoch[peer.role, default: 0]
            guard accepted == roleEpoch[peer.role, default: 0],
                  isEnrollmentActive(role: peer.role, expected: peer.enrollmentGeneration)
            else {
                Self.log.notice("Module event peer refused: module-disabled-during-handshake")
                closePendingSlotLocked(slotID)
                return
            }
            slot.fd = nil
            slot.authenticatedPeer = peer
            let connection = ModuleEventConnection(
                fd: fd,
                queue: ioQueue,
                maxOutboundFrames: configuration.maxOutboundFrames,
                maxOutboundBytes: configuration.maxOutboundBytes,
                writeCheck: { [weak self] in
                    guard let self else { return .closeStale }
                    return self.enrollmentWritePolicy(role: peer.role, expected: peer.enrollmentGeneration)
                },
                onLine: { [weak self] line in
                    self?.handleLineLocked(slotID: slotID, peer: peer, line: line) ?? false
                },
                onClose: { [weak self] closedID in
                    self?.handleConnectionClosedLocked(slotID: slotID, connectionID: closedID, peer: peer)
                }
            )
            slot.connection = connection
            pending[slotID] = slot
            connection.start()
        }
    }

    func handleLineLocked(slotID: UUID, peer: AuthenticatedPeer, line: Data) -> Bool {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        let event = ModuleEventFraming.decodeClientEvent(from: line)
        if let slot = pending.removeValue(forKey: slotID) {
            slot.timeout.cancel()
            let accepted = slot.acceptedEpoch[peer.role, default: 0]
            guard case let .ready(claimedRole, incarnation) = event,
                  claimedRole == peer.role,
                  accepted == roleEpoch[peer.role, default: 0],
                  isEnrollmentActive(role: peer.role, expected: peer.enrollmentGeneration),
                  let connection = slot.connection
            else {
                return false
            }
            let pause = triggerChannel != nil && TriggerPauseWire.decodeReady(from: line, for: peer.role) == incarnation
            promoteAuthenticatedPeerLocked(peer: peer, connection: connection, incarnation: incarnation, pause: pause)
            return true
        }
        guard let active = activePeers[peer.role] else { return false }
        switch enrollmentWritePolicy(role: peer.role, expected: active.enrollmentGeneration) {
        case .allow:
            break
        case .dropOrdinaryForQuitDrain:
            return true
        case .closeStale:
            return false
        }
        switch event {
        case nil:
            return receiveTriggerLine(line, peer: peer, connection: active.connection)
        case .ready:
            return true
        case let .cancelEpisode(episodeID):
            guard peer.role == .triggers else { return false }
            let handler = onCancelEpisode
            DispatchQueue.main.async { MainActor.assumeIsolated { handler(episodeID) } }
            return true
        }
    }

    func promoteAuthenticatedPeerLocked(
        peer: AuthenticatedPeer,
        connection: ModuleEventConnection,
        incarnation: UUID,
        pause: Bool = false
    ) {
        let key = PeerProcessKey(
            role: peer.role,
            pid: peer.identity.pid,
            startTime: peer.startTime,
            pidVersion: peer.identity.pidVersion
        )
        let previous = activePeers[peer.role]
        activePeers[peer.role] = ActivePeer(
            key: key,
            enrollmentGeneration: peer.enrollmentGeneration,
            connection: connection,
            incarnation: incarnation
        )
        if let previous, previous.connection.id != connection.id {
            previous.connection.close()
        }
        if peer.role == .triggers {
            let trigger = TriggerPeer(connectionID: connection.id, pid: key.pid, generation: peer.enrollmentGeneration, incarnation: incarnation)
            currentTrigger.withLock { $0 = pause ? trigger : nil }
            if let triggerChannel {
                DispatchQueue.main.async { MainActor.assumeIsolated { triggerChannel.ready(pause ? trigger : nil) } }
            }
        }
        let readyHandler = onPeerReady
        DispatchQueue.main.async { MainActor.assumeIsolated { readyHandler(peer.role, key, incarnation) } }
    }

    func handleConnectionClosedLocked(slotID: UUID, connectionID: UUID, peer: AuthenticatedPeer) {
        dispatchPrecondition(condition: .onQueue(ioQueue))
        if let slot = pending.removeValue(forKey: slotID) {
            slot.timeout.cancel()
        }
        let key = PeerProcessKey(
            role: peer.role,
            pid: peer.identity.pid,
            startTime: peer.startTime,
            pidVersion: peer.identity.pidVersion
        )
        if let current = activePeers[peer.role], current.connection.id == connectionID {
            activePeers.removeValue(forKey: peer.role)
            if peer.role == .triggers { currentTrigger.withLock { $0 = nil } }
            let disconnectHandler = onPeerDisconnected
            DispatchQueue.main.async { MainActor.assumeIsolated { disconnectHandler(peer.role, key) } }
        }
    }

    func closePendingSlotLocked(_ slotID: UUID) {
        guard let slot = pending.removeValue(forKey: slotID) else { return }
        slot.timeout.cancel()
        if let fd = slot.fd { Darwin.close(fd) }
        slot.connection?.close()
    }

    func closeAllPendingLocked() {
        for slotID in Array(pending.keys) {
            closePendingSlotLocked(slotID)
        }
    }
}
