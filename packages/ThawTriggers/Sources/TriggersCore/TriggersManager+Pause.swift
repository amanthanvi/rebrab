//
//  TriggersManager+Pause.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Associates the engine's local snapshot ID with one revision on one authenticated connection.
@MainActor
final class TriggerSync {
    let send: TriggersManager.SyncSender
    var wire: TriggerPauseWire?
    var sent: UUID?
    var revision: UInt64 = 0

    init(send: @escaping TriggersManager.SyncSender) {
        self.send = send
    }

    func invalidate() {
        wire = nil
        sent = nil
        revision = 0
    }

    func synchronize(_ engine: TriggerEngine) {
        guard let wire, let pause = engine.pause, pause.session != nil, !pause.acknowledged,
              sent != pause.snapshot.id, let desired = pause.snapshot.wire else { return }
        let fresh = pause.snapshot.eligible.map { $0.key.descriptor($0.value) }
        guard let eligible = try? TriggerHoldSnapshot(fresh), revision < UInt64.max,
              let pair = wire.encodeSync(revision: revision + 1, desired: desired, eligible: eligible) else { return }
        sent = pause.snapshot.id
        revision += 1
        send(wire, pair.desired, pair.eligibility)
    }
}

public extension TriggersManager {
    typealias SyncSender = @MainActor (TriggerPauseWire, Data, Data) -> Void

    var currentWire: TriggerPauseWire? { channel?.wire }

    /// A new epoch invalidates every source, including previously queued script results. A new
    /// connection additionally retires all profile authority until the next authenticated report.
    func receivePause(_ wire: TriggerPauseWire, zen: Bool) {
        guard let engine, let channel else { return }
        let previous = channel.wire
        channel.invalidate()
        stopSampling()
        channel.wire = wire
        if let session = engine.pause?.session, previous?.connectionID == wire.connectionID {
            engine.setZen(zen, session: session)
        } else {
            engine.beginHostSession(zen: zen)
        }
    }

    func receiveAck(_ line: Data, after sequence: UInt64) {
        guard let engine, let pause = engine.pause, let channel, let wire = channel.wire,
              let sent = channel.sent, sent == pause.snapshot.id, let desired = pause.snapshot.wire,
              let ack = wire.decodeSyncAck(from: line, after: sequence, revision: channel.revision, desired: desired)
        else { return }
        let retained = EngineHoldSnapshot(wire: ack.retained).desired
        if pause.acknowledged {
            // An authorized hold URL completed after the removal-only acknowledgment.
            for (key, lifetime) in retained where pause.snapshot.desired[key] == lifetime {
                engine.confirmHold(key, snapshot: sent)
            }
            return
        }
        let wasSampling = pause.canSample
        guard engine.acknowledgeHolds(sent, retained: retained) else { return }
        if !wasSampling, pause.canSample { startSampling() }
    }

    /// Stamp before handing a request to the asynchronous host link. Replacing a socket or
    /// entering and leaving Zen can never make an old URL current again.
    func actionURL(_ url: URL) -> URL? {
        guard let channel, let wire = channel.wire, let engine, engine.canAct,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "trigger-epoch", value: wire.epoch.uuidString))
        if url.host != "apply-profile" {
            guard engine.pause?.acknowledged == true else { return nil }
            items.append(URLQueryItem(name: "trigger-revision", value: String(channel.revision)))
        }
        components.queryItems = items
        return components.url
    }
}

public extension TriggersManager {
    /// Rebrab authentically reported no active profile: clears any stale restore target and releases the hold.
    func activeProfileCleared() {
        engine?.activeProfileCleared(session: engine?.pause?.session)
    }

    /// Re-arms the profile-report hold on socket disconnect until reconnect delivers a fresh authenticated snapshot.
    func rearmAwaitingProfileReport() {
        if let channel {
            channel.invalidate()
            stopSampling()
        }
        engine?.rearmAwaitingProfileReport(session: engine?.pause?.session)
    }

    /// Whether Triggers is still holding profile switches waiting for an authenticated host snapshot.
    var isAwaitingProfileReport: Bool {
        engine?.awaitingProfileReport ?? false
    }

    /// The active profile ID last reported to the engine, if any.
    var currentProfileID: UUID? {
        engine?.currentProfileID
    }
}
