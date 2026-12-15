//
//  ModuleEventServer+Triggers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

public extension ModuleEventServer {
    /// The accepted socket, distinct even after a reconnect from the very same process.
    struct TriggerPeer: Equatable, Sendable {
        public let connectionID: UUID
        public let pid: pid_t
        let generation: ModuleEnrollmentGeneration
        public let incarnation: UUID
    }

    struct TriggerChannel: Sendable {
        let ready: @MainActor @Sendable (TriggerPeer?) -> Void
        let receive: @MainActor @Sendable (TriggerPeer, Data) -> Void

        public init(
            ready: @escaping @MainActor @Sendable (TriggerPeer?) -> Void,
            receive: @escaping @MainActor @Sendable (TriggerPeer, Data) -> Void
        ) {
            self.ready = ready
            self.receive = receive
        }
    }

    /// Recheck at the action boundary, even before a queued main-actor EOF has been delivered.
    func isCurrentTrigger(_ peer: TriggerPeer) -> Bool {
        guard currentTrigger.withLock({ $0 }) == peer else { return false }
        guard let status = configuration.currentEnrollmentStatus else { return true }
        return status(.triggers) == .active(peer.generation)
    }

    internal func receiveTriggerLine(_ line: Data, peer: AuthenticatedPeer, connection: ModuleEventConnection) -> Bool {
        guard peer.role == .triggers, let triggerChannel, let trigger = currentTrigger.withLock({ $0 }),
              trigger.connectionID == connection.id, trigger.pid == peer.identity.pid else { return false }
        DispatchQueue.main.async { [weak self] in
            guard self?.isCurrentTrigger(trigger) == true else { return }
            MainActor.assumeIsolated { triggerChannel.receive(trigger, line) }
        }
        return true
    }

    /// A partial pair must not leave the client sampling forever after the host has stopped listening.
    func disconnectTrigger(_ trigger: TriggerPeer) {
        ioQueue.async { [weak self] in
            guard let self, self.isCurrentTrigger(trigger),
                  let peer = self.activePeers[.triggers], peer.connection.id == trigger.connectionID else { return }
            peer.connection.close()
        }
    }

    func sendPause(to trigger: TriggerPeer, encode: @escaping @Sendable (UInt64) -> Data?) {
        ioQueue.async { [weak self] in
            guard let self, !self.isStopped, !self.isQuitting, self.isCurrentTrigger(trigger),
                  let peer = self.activePeers[.triggers], peer.connection.id == trigger.connectionID else { return }
            self.nextSequence += 1
            guard let frame = encode(self.nextSequence) else {
                peer.connection.close()
                return
            }
            _ = peer.connection.enqueue(frame)
        }
    }
}
