//
//  TriggerPauseHost.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarModel
import ThawModuleKit

/// One authenticated Triggers connection. A sync can only shorten or remove registrations. A new
/// hold still goes through the normal URI approval and reveal gates and must match this revision.
@MainActor
final class TriggerPauseHost {
    typealias Hold = TriggerHoldDescriptor
    typealias Snapshot = TriggerHoldSnapshot
    typealias Encode = @Sendable (UInt64) -> Data?

    struct Admission: Sendable {
        var epoch: UUID?
        var hold: Hold?
        var restoreOwner: TriggerProfileOwner?
        var connectionID: UUID?

        /// A switch admitted before a reconnect can finish. Its new peer should learn
        /// the current selection, without inheriting the old peer's restore authority.
        func tag(_ request: String?, for currentConnection: UUID?) -> String? {
            connectionID == nil || connectionID == currentConnection ? request : nil
        }
    }

    @TaskLocal static var profileAdmission = Admission()

    let sender: String
    let pid: pid_t
    let controls: TriggerControlHost
    private(set) var wire: TriggerPauseWire
    private(set) var zen: Bool
    private let isCurrent: @MainActor () -> Bool
    private let send: @MainActor (@escaping Encode) -> Void
    private let disconnect: @MainActor () -> Void
    private let now: @MainActor () -> UInt64
    private let release: @MainActor (Hold.Key, String) -> Void
    private let isHeld: @MainActor (Hold.Key, String) -> Bool
    private var revision: UInt64 = 0
    private var pending: TriggerPauseWire.PendingSync?
    private var desired: Snapshot?
    private var eligible: Snapshot?
    private var registered: [Hold.Key: Hold] = [:]
    private var expiry: Task<Void, Never>?
    private var pairTimeout: Task<Void, Never>?
    private var closed = false

    init(
        sender: String,
        pid: pid_t,
        wire: TriggerPauseWire,
        zen: Bool,
        isCurrent: @escaping @MainActor () -> Bool,
        send: @escaping @MainActor (@escaping Encode) -> Void,
        controls: TriggerControlHost = TriggerControlHost(),
        disconnect: @escaping @MainActor () -> Void = {},
        now: @escaping @MainActor () -> UInt64 = TriggerPauseHost.continuousTime,
        release: @escaping @MainActor (Hold.Key, String) -> Void = TriggerPauseHost.release,
        isHeld: @escaping @MainActor (Hold.Key, String) -> Bool = TriggerPauseHost.isHeld
    ) {
        self.controls = controls
        self.sender = sender
        self.pid = pid
        self.wire = wire
        self.zen = zen
        self.isCurrent = isCurrent
        self.send = send
        self.disconnect = disconnect
        self.now = now
        self.release = release
        self.isHeld = isHeld
        send { wire.encodeHello(sequence: $0, zen: zen) }
    }

    func accepts(_ epoch: UUID) -> Bool {
        !closed && !zen && wire.epoch == epoch && isCurrent()
    }

    func close() {
        closed = true
        clear()
    }

    private func rejectSync() {
        close()
        disconnect()
    }

    func setZen(_ active: Bool) {
        guard !closed, zen != active else { return }
        let previous = wire
        let epoch = UUID()
        guard let next = TriggerPauseWire(
            role: .triggers, incarnation: previous.incarnation, host: previous.host, connectionID: previous.connectionID, epoch: epoch
        ) else { return rejectSync() }
        wire = next
        zen = active
        clear()
        send { previous.encodeEpoch(epoch, sequence: $0, zen: active) }
    }

    private func clear() {
        controls.clear()
        revision = 0
        pending = nil
        pairTimeout?.cancel()
        pairTimeout = nil
        desired = nil
        eligible = nil
        replaceRegistrations([])
    }

    func receive(_ line: Data) {
        guard !closed, isCurrent() else { return }
        if let first = wire.decodeSync(from: line, after: revision) {
            revision = first.revision
            desired = nil
            eligible = nil
            pending = first
            pairTimeout?.cancel()
            pairTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.rejectSync()
            }
            return
        }
        if pending == nil, let state = wire.decodeControls(from: line) {
            guard !zen, revision > 0 else { return }
            controls.update(
                state,
                isCurrent: { [weak self, wire] in self?.accepts(wire.epoch) == true },
                send: { [weak self] in self?.sendCommand($0) }
            )
            return
        }
        guard let pending else { return }
        self.pending = nil
        pairTimeout?.cancel()
        pairTimeout = nil
        guard let pair = pending.complete(with: line),
              let existing = try? Snapshot(registered.values.filter { isHeld($0.key, sender) }),
              let canonical = try? Snapshot(pair.desired.holds.filter(Self.hasCanonicalKey)),
              let retained = try? canonical.retained(
                  from: existing, at: now(), canonicalItemID: { MenuBarItemTag.canonicalPersistentIdentifier($0) }
              ) else { return rejectSync() }
        // A saved rule can contain a legacy alias. Acknowledge the exact wire snapshot
        // and omit that one key from admission without disconnecting the other rules.
        desired = pair.desired
        eligible = try? Snapshot(pair.eligible.holds.filter(Self.hasCanonicalKey))
        replaceRegistrations(zen ? [] : retained.holds)
        acknowledge()
    }

    func run(_ choice: TriggerRunChoice) -> Bool {
        guard accepts(wire.epoch), revision > 0, controls.consume(choice) else { return false }
        sendCommand(.run(id: choice.id, token: choice.token))
        return true
    }

    private func sendCommand(_ command: TriggerControlCommand) {
        let issued = Date.now
        send { [wire] in wire.encodeCommand(command, sequence: $0, issued: issued) }
    }

    private func acknowledge() {
        guard let desired, let retained = try? Snapshot(Array(registered.values)) else { return rejectSync() }
        send { [wire, revision] in wire.encodeSyncAck(sequence: $0, revision: revision, desired: desired, retained: retained) }
    }

    /// The caller has already authenticated the URI sender. Validate the URL against the socket
    /// before letting the action use that sender's ordinary privileges.
    func admit(_ route: SettingsURIRoute, url: URL, process: pid_t?) -> Admission? {
        guard process == pid, let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.filter({ $0.name == "trigger-epoch" }).map(\.value) == [wire.epoch.uuidString],
              accepts(wire.epoch), revision > 0 else { return nil }
        if case let .launcher(.applyProfile, request) = route {
            guard request.profileEpisode != nil, request.requestId != nil else { return nil }
            let owners = query.filter { $0.name == "trigger-restore-request" }
            guard !owners.isEmpty else { return Admission(epoch: wire.epoch, connectionID: wire.connectionID) }
            guard owners.count == 1, let value = owners.first?.value, let request = UUID(uuidString: value),
                  let owner = ProfileSwitchAnnouncer.restoreOwner(for: request) else { return nil }
            return Admission(epoch: wire.epoch, restoreOwner: owner, connectionID: wire.connectionID)
        }
        let key: Hold.Key
        switch route {
        case let .revealItem(nil, id?, true): key = .item(id)
        case .revealSection(true): key = .hiddenSection
        default: return nil
        }
        guard query.filter({ $0.name == "trigger-revision" }).map(\.value) == [String(revision)],
              let hold = eligible?.holds.first(where: { $0.key == key }),
              desired?.holds.contains(hold) == true, registered[key] != hold,
              hold.expiresAtNanoseconds.map({ $0 > now() }) ?? true else { return nil }
        return Admission(epoch: wire.epoch, hold: hold)
    }

    /// The reveal route can decline the request. Only confirm what was really registered.
    func didDispatch(_ admission: Admission) {
        guard let hold = admission.hold, isHeld(hold.key, sender) else { return }
        guard admission.epoch == wire.epoch, accepts(wire.epoch), eligible?.holds.contains(hold) == true else {
            release(hold.key, sender)
            return
        }
        registered[hold.key] = hold
        expire()
        acknowledge()
    }

    private func expire() {
        let time = now()
        replaceRegistrations(registered.values.filter { $0.expiresAtNanoseconds.map { $0 > time } ?? true })
    }

    private func replaceRegistrations(_ retained: [Hold]) {
        expiry?.cancel()
        expiry = nil
        let previous = registered
        registered = Dictionary(uniqueKeysWithValues: retained.map { ($0.key, $0) })
        for key in previous.keys where registered[key] == nil { release(key, sender) }
        guard let next = retained.compactMap(\.expiresAtNanoseconds).min() else { return }
        let time = now()
        let delay = next > time ? next - time : 0
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .nanoseconds(Int64(clamping: delay)))
            guard !Task.isCancelled else { return }
            self?.expire()
        }
    }
}

private extension TriggerPauseHost {
    static func hasCanonicalKey(_ hold: Hold) -> Bool {
        guard case let .item(id) = hold.key else { return true }
        return MenuBarItemTag.canonicalPersistentIdentifier(id) == id
    }

    static func continuousTime() -> UInt64 {
        var scale = mach_timebase_info_data_t()
        guard mach_timebase_info(&scale) == KERN_SUCCESS, scale.denom > 0 else { return .max }
        return UInt64(clamping: UInt128(mach_continuous_time()) * UInt128(scale.numer) / UInt128(scale.denom))
    }

    static func release(_ key: Hold.Key, sender: String) {
        switch key {
        case let .item(id): HeldItemReveals.current?.release(id, for: sender)
        case .hiddenSection: HeldSectionReveals.current?.release(for: sender)
        }
    }

    static func isHeld(_ key: Hold.Key, sender: String) -> Bool {
        switch key {
        case let .item(id): HeldItemReveals.current?.isHeld(id, by: sender) == true
        case .hiddenSection: HeldSectionReveals.current?.senders.contains(sender) == true
        }
    }
}
