//
//  TriggerPauseWire.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Opt-in Triggers v1 messages. The connection owner supplies the authenticated role, host and ready
/// incarnation. It must still verify socket liveness at delivery, serialize changes, and discard this
/// value on replacement. Neither ready nor an inhibit acknowledgment enables effects on its own.
public struct TriggerPauseWire: Equatable, Sendable {
    public let incarnation: UUID
    public let host: HostIncarnation
    public let connectionID: UUID
    public let epoch: UUID

    /// The host supplies its accepted connection ID and a fresh epoch. The module learns both from hello.
    public init?(role: ModuleIdentifier, incarnation: UUID, host: HostIncarnation, connectionID: UUID, epoch: UUID) {
        guard role == .triggers, host.pid > 0 else { return nil }
        self.incarnation = incarnation
        self.host = host
        self.connectionID = connectionID
        self.epoch = epoch
    }

    private static let version = 1

    private struct Ready: Encodable {
        let v: Int
        let type: String
        let module: ModuleIdentifier
        let incarnation: UUID
        let pauseVersion: Int
    }

    public static func encodeReady(for role: ModuleIdentifier, incarnation: UUID) -> Data? {
        guard role == .triggers else { return nil }
        let ready = Ready(v: ModuleEventFraming.protocolVersion, type: "ready", module: role, incarnation: incarnation, pauseVersion: version)
        return ModuleEventFraming.encodeFrame(ready)
    }

    /// A missing or unsupported capability still leaves ordinary v1 ready decoding available.
    public static func decodeReady(from line: Data, for role: ModuleIdentifier) -> UUID? {
        guard role == .triggers, fits(line),
              case let .ready(.triggers, incarnation) = ModuleEventFraming.decodeClientEvent(from: line),
              acceptsReadyFields(line) else { return nil }
        return incarnation
    }

    // The ordinary decoder already validates the v1 object. Check its original members too:
    // keyed decoding loses duplicate fields and can round a fractional version to an integer.
    // Unlike later frames, ready is extensible and cannot require a fixed ordering or field set.
    private static func acceptsReadyFields(_ line: Data) -> Bool {
        // JSON escapes can spell the same name. Distinct Unicode scalar sequences remain distinct.
        var names: Set<Data> = []
        guard let opening = line.firstIndex(of: UInt8(ascii: "{")),
              let closing = line.lastIndex(of: UInt8(ascii: "}")), opening < closing else { return false }
        var start = opening + 1
        let delimiters = readyDelimiters(line[start ..< closing])
        var colon: Int?
        let decoder = JSONDecoder()
        for index in delimiters {
            if line[index] == UInt8(ascii: ":") {
                colon = index
                continue
            }
            guard let split = colon,
                  let name = try? decoder.decode(String.self, from: line[start ..< split]),
                  names.insert(Data(name.utf8)).inserted else { return false }
            if name == "v" || name == "pauseVersion" {
                let number = String(data: line[(split + 1) ..< index], encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let expected = name == "v" ? ModuleEventFraming.protocolVersion : version
                guard number == String(expected) else { return false }
            }
            start = index + 1
            colon = nil
        }
        return names.contains(Data("v".utf8)) && names.contains(Data("pauseVersion".utf8))
    }

    /// Locate the top-level separators only. Quoted punctuation and nested extensions are opaque.
    private static func readyDelimiters(_ line: Data) -> [Int] {
        var delimiters: [Int] = []
        var depth = 0
        var quoted = false
        var escaped = false
        for index in line.indices {
            let byte = line[index]
            if escaped {
                escaped = false
            } else if quoted && byte == UInt8(ascii: "\\") {
                escaped = true
            } else if byte == UInt8(ascii: "\"") {
                quoted.toggle()
            } else if !quoted {
                switch byte {
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                case UInt8(ascii: ":"), UInt8(ascii: ","):
                    if depth == 0 { delimiters.append(index) }
                default: break
                }
            }
        }
        delimiters.append(line.endIndex)
        return delimiters
    }

    private struct Frame: Codable {
        let v: Int
        let type: String
        let pauseVersion: Int
        let module: ModuleIdentifier
        let incarnation: UUID
        let hostPID: pid_t
        let hostPIDVersion: Int32
        let hostStartTime: UInt64?
        let connectionID: UUID
        let epoch: UUID
        var sequence: UInt64?
        var nextEpoch: UUID?
        var on: Bool?
        var change: UInt64?
        var revision: UInt64?
        var holds: TriggerHoldSnapshot?
        var eligibility: [String?]?
        var controls: TriggerControlState?
        var command: TriggerControlCommand?
        var issued: Date?

        func encoded() -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return ModuleEventFraming.encodeFrame(self, using: encoder)
        }
    }

    private func frame(_ type: String, sequence: UInt64? = nil) -> Frame {
        Frame(
            v: ModuleEventFraming.protocolVersion,
            type: type,
            pauseVersion: Self.version,
            module: .triggers,
            incarnation: incarnation,
            hostPID: host.pid,
            hostPIDVersion: host.pidVersion,
            hostStartTime: host.startTime,
            connectionID: connectionID,
            epoch: epoch,
            sequence: sequence
        )
    }

    // The socket delivers a line without its LF. Also accept a complete line straight from the encoder.
    private static func fits(_ line: Data) -> Bool {
        guard ModuleEventFraming.validateLine(line) else { return false }
        let body = line.last == 0x0A ? line.dropLast() : line
        return body.count < ModuleEventFraming.maxLineBytes && !body.contains(0x0A)
    }

    private static func read(_ line: Data) -> Frame? {
        guard fits(line) else { return nil }
        return try? JSONDecoder().decode(Frame.self, from: line)
    }

    // After negotiation v1 requires the exact encoding for this direction and these pinned identities.
    // Reconstructing from just the expected fields also rejects duplicate keys and lossy number coercions.
    private static func matches(_ line: Data, _ expected: Data?) -> Bool {
        guard let expected else { return false }
        return line.last == 0x0A ? line == expected : line == expected.dropLast()
    }

    public func encodeHello(sequence: UInt64, zen: Bool) -> Data? {
        guard sequence > 0 else { return nil }
        var message = frame("pauseHello", sequence: sequence)
        message.on = zen
        return message.encoded()
    }

    /// Only while waiting for hello on the socket that sent ready. Host sequences can skip other roles' events.
    public static func decodeHello(
        from line: Data,
        for role: ModuleIdentifier,
        incarnation: UUID,
        host: HostIncarnation,
        after lastSequence: UInt64
    ) -> (wire: Self, sequence: UInt64, zen: Bool)? {
        guard let message = read(line), let sequence = message.sequence, sequence > lastSequence, let zen = message.on,
              let wire = Self(role: role, incarnation: incarnation, host: host, connectionID: message.connectionID, epoch: message.epoch),
              matches(line, wire.encodeHello(sequence: sequence, zen: zen)) else { return nil }
        return (wire, sequence, zen)
    }

    /// On a cause change announce the new epoch against the previous one before acknowledging in the new epoch.
    public func encodeEpoch(_ next: UUID, sequence: UInt64, zen: Bool) -> Data? {
        guard sequence > 0, next != epoch else { return nil }
        var message = frame("pauseEpoch", sequence: sequence)
        message.nextEpoch = next
        message.on = zen
        return message.encoded()
    }

    public func decodeEpoch(from line: Data, after lastSequence: UInt64) -> (wire: Self, sequence: UInt64, zen: Bool)? {
        guard let message = Self.read(line), let sequence = message.sequence, sequence > lastSequence,
              let next = message.nextEpoch, let zen = message.on,
              Self.matches(line, encodeEpoch(next, sequence: sequence, zen: zen)),
              let wire = Self(role: .triggers, incarnation: incarnation, host: host, connectionID: connectionID, epoch: next) else { return nil }
        return (wire, sequence, zen)
    }

    public func encodeInhibit(change: UInt64, on: Bool) -> Data? {
        guard change > 0 else { return nil }
        var message = frame("pauseInhibit")
        message.change = change
        message.on = on
        return message.encoded()
    }

    /// Start at one even for an initial off. A gap or wrap requires resynchronization.
    public func decodeInhibit(from line: Data, after lastChange: UInt64) -> (change: UInt64, on: Bool)? {
        guard let message = Self.read(line), let change = message.change, change > 0, change - 1 == lastChange,
              let on = message.on, Self.matches(line, encodeInhibit(change: change, on: on)) else { return nil }
        return (change, on)
    }

    public func encodeInhibitAck(sequence: UInt64, change: UInt64, inhibited: Bool) -> Data? {
        guard sequence > 0, change > 0 else { return nil }
        var message = frame("pauseInhibitAck", sequence: sequence)
        message.change = change
        message.on = inhibited
        return message.encoded()
    }

    /// The host returns the combined state for the latest outstanding change.
    public func decodeInhibitAck(from line: Data, after lastSequence: UInt64, change: UInt64) -> (sequence: UInt64, inhibited: Bool)? {
        guard let message = Self.read(line), let sequence = message.sequence, sequence > lastSequence,
              let on = message.on, Self.matches(line, encodeInhibitAck(sequence: sequence, change: change, inhibited: on)) else { return nil }
        return (sequence, on)
    }
}

extension TriggerPauseWire {
    /// Send both lines in order. A full desired array can leave too little room for the freshly true
    /// rules' shorter deadlines. A second line uses one value per sorted row and never repeats a key.
    /// Neither line adds, extends or presents a hold. Only separately authorized requests can do that.
    public func encodeSync(revision: UInt64, desired: TriggerHoldSnapshot, eligible: TriggerHoldSnapshot) -> (desired: Data, eligibility: Data)? {
        guard let values = Self.lifetimes(of: eligible, within: desired),
              let first = encodeHolds(revision: revision, holds: desired),
              let second = encodeEligibility(revision: revision, values: values) else { return nil }
        return (first, second)
    }

    /// Fence the previous revision immediately. Keep at most one pending pair and discard it on a
    /// transition, replacement, malformed line or timeout. Stay gated until the complete pair is acknowledged.
    public func decodeSync(from line: Data, after lastRevision: UInt64) -> PendingSync? {
        guard let message = Self.read(line), let revision = message.revision, revision > lastRevision,
              let desired = message.holds, Self.matches(line, encodeHolds(revision: revision, holds: desired)) else { return nil }
        return PendingSync(wire: self, revision: revision, desired: desired)
    }

    public struct PendingSync: Sendable {
        fileprivate let wire: TriggerPauseWire
        public let revision: UInt64
        fileprivate let desired: TriggerHoldSnapshot

        /// Intersect only the desired set with existing registrations. Fresh eligibility can be shorter
        /// than the retained lifetime and applies only within the acknowledged, authorized lifetime.
        public func complete(with line: Data) -> (desired: TriggerHoldSnapshot, eligible: TriggerHoldSnapshot)? {
            guard let values = TriggerPauseWire.read(line)?.eligibility, values.count == desired.holds.count,
                  TriggerPauseWire.matches(line, wire.encodeEligibility(revision: revision, values: values)) else { return nil }
            var fresh: [TriggerHoldDescriptor] = []
            for (hold, value) in zip(desired.holds, values) {
                guard let value else { continue }
                if value.isEmpty {
                    fresh.append(hold)
                } else {
                    guard let deadline = UInt64(value), String(deadline) == value,
                          hold.expiresAtNanoseconds.map({ deadline < $0 }) ?? true else { return nil }
                    fresh.append(TriggerHoldDescriptor(key: hold.key, expiresAtNanoseconds: deadline))
                }
            }
            guard let eligible = try? TriggerHoldSnapshot(fresh) else { return nil }
            return (desired, eligible)
        }
    }

    /// Return the actual removal-only intersection, which may be empty. Both peers still check live
    /// deadlines and the host validates app-specific item identities before accepting the revision.
    public func encodeSyncAck(sequence: UInt64, revision: UInt64, desired: TriggerHoldSnapshot, retained: TriggerHoldSnapshot) -> Data? {
        guard sequence > 0, Self.lifetimes(of: retained, within: desired) != nil else { return nil }
        return encodeHolds(revision: revision, holds: retained, sequence: sequence)
    }

    public func decodeSyncAck(
        from line: Data,
        after lastSequence: UInt64,
        revision: UInt64,
        desired: TriggerHoldSnapshot
    ) -> (sequence: UInt64, retained: TriggerHoldSnapshot)? {
        guard let message = Self.read(line), let sequence = message.sequence, sequence > lastSequence, let retained = message.holds,
              Self.matches(line, encodeSyncAck(sequence: sequence, revision: revision, desired: desired, retained: retained)) else { return nil }
        return (sequence, retained)
    }

    private func encodeHolds(revision: UInt64, holds: TriggerHoldSnapshot, sequence: UInt64? = nil) -> Data? {
        guard revision > 0 else { return nil }
        var message = frame(sequence == nil ? "pauseSync" : "pauseSyncAck", sequence: sequence)
        message.revision = revision
        message.holds = holds
        return message.encoded()
    }

    private func encodeEligibility(revision: UInt64, values: [String?]) -> Data? {
        var message = frame("pauseEligibility")
        message.revision = revision
        message.eligibility = values
        return message.encoded()
    }

    // Null means ineligible, "" takes the desired lifetime, a decimal string shortens it. Each value
    // costs fewer bytes than its corresponding canonical row, even for the shortest possible item ID.
    private static func lifetimes(of subset: TriggerHoldSnapshot, within desired: TriggerHoldSnapshot) -> [String?]? {
        var remaining = Dictionary(uniqueKeysWithValues: subset.holds.map { ($0.key, $0) })
        var values: [String?] = []
        for hold in desired.holds {
            guard let member = remaining.removeValue(forKey: hold.key) else {
                values.append(nil)
                continue
            }
            if hold == member {
                values.append("")
            } else {
                guard let earlier = member.expiresAtNanoseconds,
                      hold.expiresAtNanoseconds.map({ earlier < $0 }) ?? true else { return nil }
                values.append(String(earlier))
            }
        }
        return remaining.isEmpty ? values : nil
    }
}

extension TriggerPauseWire {
    /// The client checks the envelope on its socket queue. The manager then validates the acknowledgment
    /// against the exact revision and hold set it sent, which can already have changed on the main actor.
    func acknowledgmentSequence(_ line: Data, after last: UInt64) -> UInt64? {
        guard let message = Self.read(line), let sequence = message.sequence, sequence > last,
              let revision = message.revision, let holds = message.holds,
              Self.matches(line, encodeHolds(revision: revision, holds: holds, sequence: sequence)) else { return nil }
        return sequence
    }
}

extension TriggerPauseWire {
    public func encodeControls(_ state: TriggerControlState) -> Data? {
        guard state.isValid else { return nil }
        var message = frame("triggerControls")
        message.controls = state
        return message.encoded()
    }

    public func decodeControls(from line: Data) -> TriggerControlState? {
        guard let controls = Self.read(line)?.controls, Self.matches(line, encodeControls(controls)) else { return nil }
        return controls
    }

    public func encodeCommand(_ command: TriggerControlCommand, sequence: UInt64, issued: Date) -> Data? {
        guard sequence > 0, command.isValid else { return nil }
        var message = frame("triggerCommand", sequence: sequence)
        message.command = command
        message.issued = issued
        return message.encoded()
    }

    public func decodeCommand(
        from line: Data, after last: UInt64
    ) -> (command: TriggerControlCommand, sequence: UInt64, issued: Date)? {
        guard let message = Self.read(line), let command = message.command, let sequence = message.sequence,
              sequence > last, let issued = message.issued,
              Self.matches(line, encodeCommand(command, sequence: sequence, issued: issued)) else { return nil }
        return (command, sequence, issued)
    }
}
