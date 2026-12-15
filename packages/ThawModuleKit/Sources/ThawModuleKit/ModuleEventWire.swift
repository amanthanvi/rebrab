//
//  ModuleEventWire.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Identifies a specific running host process instance so sequence numbers and quit state reset cleanly
/// across host restarts.
public struct HostIncarnation: Hashable, Sendable {
    public let pid: pid_t
    public let startTime: UInt64?
    public let pidVersion: Int32

    public init(pid: pid_t, startTime: UInt64?, pidVersion: Int32) {
        self.pid = pid
        self.startTime = startTime
        self.pidVersion = pidVersion
    }
}

/// Why Rebrab's active profile changed on the authenticated module channel.
public enum ActiveProfileOrigin: Codable, Equatable, Sendable {
    case snapshot
    case profileApply(requestID: String?)
    /// Reapplying after spacing or settling is distinct from choosing the same profile by hand.
    case maintenance(attemptedProfileID: UUID)
    case create
    case delete(deletedID: UUID)
    case undoRestore
    case launchAdopt
    /// attemptedProfileID names the profile whose apply left only its settings (optional on the wire, so v:1 decodes).
    case clearedMixed(requestID: String?, attemptedProfileID: UUID? = nil)
    case external
}

/// Outcome reported on the authenticated socket for a trigger-initiated profile apply/restore (PR 1c).
public enum TriggerApplyReceiptStatus: Codable, Equatable, Sendable {
    case inFlight
    case applied(ownershipToken: UUID)
    case appliedWithEffects(kind: String, ownershipToken: UUID, details: String?)
    case deferredUntilReadableSettle(details: String?)
    case refused(code: String, details: String?)
    case cancelled
    case timedOut
}

/// Events Rebrab sends to authenticated connected modules over the local socket.
public enum ModuleHostEvent: Equatable, Sendable {
    case profileSwitch(sequence: UInt64, switchID: UUID, phase: ProfileSwitch.Phase, event: ProfileSwitch)
    case activeProfileChanged(
        sequence: UInt64,
        revision: UInt64,
        activeProfileID: UUID?,
        activeProfileName: String?,
        ownershipToken: UUID,
        origin: ActiveProfileOrigin
    )
    case applyReceipt(
        sequence: UInt64,
        revision: UInt64,
        requestID: String,
        episodeID: String,
        profileID: UUID,
        status: TriggerApplyReceiptStatus
    )
    case invalidateTriggerHooks(sequence: UInt64)
    case hostQuitting(sequence: UInt64)

    public var sequence: UInt64 {
        switch self {
        case let .profileSwitch(sequence, _, _, _): sequence
        case let .activeProfileChanged(sequence, _, _, _, _, _): sequence
        case let .applyReceipt(sequence, _, _, _, _, _): sequence
        case let .invalidateTriggerHooks(sequence), let .hostQuitting(sequence): sequence
        }
    }
}

/// Events an authenticated module sends to Rebrab over the local socket.
public enum ModuleClientEvent: Equatable, Sendable {
    case ready(module: ModuleIdentifier, incarnation: UUID)
    case cancelEpisode(episodeID: String)
}

/// Strict `v: 1` newline-delimited JSON framing with bounded line and profile-name sizes.
public enum ModuleEventFraming {
    public static let protocolVersion = 1
    public static let maxLineBytes = 16_384
    public static let maxProfileNameUTF8Bytes = 512
    public static let maxEpisodeIDASCIIBytes = 128

    /// Truncates a string to at most `maxBytes` UTF-8 bytes without splitting any Unicode scalar.
    public static func truncateUTF8(_ text: String, maxBytes: Int = maxProfileNameUTF8Bytes) -> String {
        guard maxBytes > 0 else { return "" }
        if text.utf8.count <= maxBytes { return text }
        var byteCount = 0
        var endIndex = text.unicodeScalars.startIndex
        for scalar in text.unicodeScalars {
            let scalarBytes = scalar.utf8.count
            if byteCount + scalarBytes > maxBytes { break }
            byteCount += scalarBytes
            endIndex = text.unicodeScalars.index(after: endIndex)
        }
        return String(text.unicodeScalars[..<endIndex])
    }

    public static func isValidEpisodeID(_ episodeID: String) -> Bool {
        !episodeID.isEmpty
            && episodeID.utf8.count <= maxEpisodeIDASCIIBytes
            && episodeID.utf8.allSatisfy { $0 >= 0x21 && $0 <= 0x7E }
    }

    private struct HostWireFrame: Codable {
        let v: Int
        let type: String
        let sequence: UInt64
        var switchID: UUID?
        var phase: ProfileSwitch.Phase?
        var event: ProfileSwitch?
        var revision: UInt64?
        var activeProfileID: UUID?
        var activeProfileName: String?
        var ownershipToken: UUID?
        var origin: ActiveProfileOrigin?
        var requestID: String?
        var episodeID: String?
        var profileID: UUID?
        var status: TriggerApplyReceiptStatus?
    }

    private struct ClientWireFrame: Codable {
        let v: Int
        let type: String
        var module: ModuleIdentifier?
        var incarnation: UUID?
        var episodeID: String?
    }

    public static func encode(_ event: ModuleHostEvent) -> Data? {
        let frame: HostWireFrame
        switch event {
        case let .profileSwitch(sequence, switchID, phase, raw):
            let bounded = ProfileSwitch(
                switchID: switchID,
                profileID: raw.profileID,
                profileName: truncateUTF8(raw.profileName),
                previousProfileID: raw.previousProfileID,
                previousProfileName: raw.previousProfileName.map { truncateUTF8($0) },
                triggerEpoch: raw.triggerEpoch
            )
            frame = HostWireFrame(
                v: protocolVersion,
                type: "profileSwitch",
                sequence: sequence,
                switchID: switchID,
                phase: phase,
                event: bounded
            )
        case let .activeProfileChanged(sequence, revision, activeID, activeName, token, origin):
            frame = HostWireFrame(
                v: protocolVersion,
                type: "activeProfileChanged",
                sequence: sequence,
                revision: revision,
                activeProfileID: activeID,
                activeProfileName: activeName.map { truncateUTF8($0) },
                ownershipToken: token,
                origin: origin
            )
        case let .applyReceipt(sequence, revision, requestID, episodeID, profileID, status):
            frame = HostWireFrame(
                v: protocolVersion,
                type: "applyReceipt",
                sequence: sequence,
                revision: revision,
                requestID: requestID,
                episodeID: episodeID,
                profileID: profileID,
                status: status
            )
        case let .invalidateTriggerHooks(sequence):
            frame = HostWireFrame(v: protocolVersion, type: "invalidateTriggerHooks", sequence: sequence)
        case let .hostQuitting(sequence):
            frame = HostWireFrame(v: protocolVersion, type: "hostQuitting", sequence: sequence)
        }
        return encodeFrame(frame)
    }

    public static func encode(_ event: ModuleClientEvent) -> Data? {
        let frame: ClientWireFrame
        switch event {
        case let .ready(module, incarnation):
            frame = ClientWireFrame(v: protocolVersion, type: "ready", module: module, incarnation: incarnation)
        case let .cancelEpisode(episodeID):
            guard isValidEpisodeID(episodeID) else { return nil }
            frame = ClientWireFrame(v: protocolVersion, type: "cancelEpisode", episodeID: episodeID)
        }
        return encodeFrame(frame)
    }

    static func encodeFrame<T: Encodable>(_ frame: T, using encoder: JSONEncoder = JSONEncoder()) -> Data? {
        guard var data = try? encoder.encode(frame), !data.contains(0) else { return nil }
        data.append(0x0A)
        guard data.count <= maxLineBytes else { return nil }
        return data
    }

    public static func decodeHostEvent(from line: Data) -> ModuleHostEvent? {
        guard validateLine(line),
              let frame = try? JSONDecoder().decode(HostWireFrame.self, from: line),
              frame.v == protocolVersion
        else {
            return nil
        }
        switch frame.type {
        case "profileSwitch":
            guard let switchID = frame.switchID, let phase = frame.phase, let event = frame.event else { return nil }
            return .profileSwitch(sequence: frame.sequence, switchID: switchID, phase: phase, event: event)
        case "activeProfileChanged":
            guard let revision = frame.revision, let token = frame.ownershipToken, let origin = frame.origin else {
                return nil
            }
            return .activeProfileChanged(
                sequence: frame.sequence,
                revision: revision,
                activeProfileID: frame.activeProfileID,
                activeProfileName: frame.activeProfileName,
                ownershipToken: token,
                origin: origin
            )
        case "applyReceipt":
            guard let revision = frame.revision,
                  let requestID = frame.requestID,
                  let episodeID = frame.episodeID,
                  let profileID = frame.profileID,
                  let status = frame.status
            else {
                return nil
            }
            return .applyReceipt(
                sequence: frame.sequence,
                revision: revision,
                requestID: requestID,
                episodeID: episodeID,
                profileID: profileID,
                status: status
            )
        case "invalidateTriggerHooks":
            return .invalidateTriggerHooks(sequence: frame.sequence)
        case "hostQuitting":
            return .hostQuitting(sequence: frame.sequence)
        default:
            return nil
        }
    }

    public static func decodeClientEvent(from line: Data) -> ModuleClientEvent? {
        guard validateLine(line),
              let frame = try? JSONDecoder().decode(ClientWireFrame.self, from: line),
              frame.v == protocolVersion
        else {
            return nil
        }
        switch frame.type {
        case "ready":
            guard let module = frame.module, let incarnation = frame.incarnation else { return nil }
            return .ready(module: module, incarnation: incarnation)
        case "cancelEpisode":
            guard let episodeID = frame.episodeID, isValidEpisodeID(episodeID) else { return nil }
            return .cancelEpisode(episodeID: episodeID)
        default:
            return nil
        }
    }

    static func validateLine(_ line: Data) -> Bool {
        !line.isEmpty
            && line.count <= maxLineBytes
            && !line.contains(0)
            && String(data: line, encoding: .utf8) != nil
    }
}
