//
//  ControlResult.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The client's result, including failures for which no trustworthy reply exists.
public enum ControlResult: Equatable, Sendable {
    case reply(ControlReply)
    /// Use only while delivery can still be ruled out.
    case notSent(SendFailure)
    /// Once delivery is attempted, even a timeout cannot rule out a committed change.
    case unconfirmed(ReplyFailure)

    public enum SendFailure: Error, Sendable {
        case usage
        case notRunning
        case incompatibleBuild
        case malformedGreeting
        case ioFailure
        case busy
        case greetingTimeout
        case listenerMismatch

        fileprivate var explanation: String {
            switch self {
            case .usage: "Invalid command or arguments."
            case .notRunning: "Rebrab is not running."
            case .incompatibleBuild: "This build of Rebrab does not support command results."
            case .malformedGreeting: "Invalid greeting."
            case .ioFailure: "Connection failed."
            case .busy: "Rebrab is busy."
            case .greetingTimeout: "Timed out waiting for the greeting."
            case .listenerMismatch: "Could not verify the running app."
            }
        }
    }

    public enum ReplyFailure: Sendable {
        case timeout
        case ioFailure
        case malformedReply

        fileprivate var explanation: String {
            switch self {
            case .timeout: "Timed out waiting for the reply."
            case .ioFailure: "Could not read the reply."
            case .malformedReply: "Invalid reply."
            }
        }
    }

    /// Decode one complete terminal line after the request may have been delivered.
    public init(decoding data: Data, for requirement: ControlReply.Requirement) {
        guard let reply = ControlReply(decoding: data, for: requirement) else {
            self = .unconfirmed(.malformedReply)
            return
        }
        self = .reply(reply)
    }

    /// Exit 75 is transient and guarantees no effect. After 74, check the current
    /// state before retrying because the command or a grant write may have taken effect.
    public var exitCode: Int32 {
        switch self {
        case .reply(let reply): reply.exitCode
        case .notSent(.usage): 64
        case .notSent(.notRunning), .notSent(.incompatibleBuild), .notSent(.malformedGreeting), .notSent(.ioFailure): 69
        case .unconfirmed: 74
        case .notSent(.busy), .notSent(.greetingTimeout): 75
        case .notSent(.listenerMismatch): 77
        }
    }

    /// A single line of local text. Never append peer data or an underlying error.
    public var message: String {
        let unknown = "approval=unknown outcome=unknown"
        let caution = "Check the current state before repeating the command."
        switch self {
        case .notSent(let failure):
            return "\(unknown) Command not sent. \(failure.explanation)"
        case .unconfirmed(let failure):
            return "\(unknown) \(failure.explanation) \(caution)"
        case .reply(let reply):
            let fields = "approval=\(reply.approval.rawValue) outcome=\(reply.outcome.rawValue)"
            if let reason = reply.reason { return "\(fields) \(reason.explanation)" }
            switch reply.outcome {
            case .busy, .noRequest: return "\(fields) The command did not run."
            case .unconfirmed, .partial, .ioFailure: return "\(fields) \(caution)"
            default: return fields
            }
        }
    }
}

private extension ControlReply.DenialReason {
    var explanation: String {
        switch self {
        case .noAnswer: "The approval request timed out."
        case .teamSignedCLI: "The command-line tool did not meet the signing requirement."
        case .interpreter: "Rebrab cannot approve an interpreter."
        case .cooldown: "This sender was recently denied."
        case .backoff: "Rebrab has paused approval requests."
        }
    }
}

private extension ControlReply {
    var exitCode: Int32 {
        switch outcome {
        case .applied, .granted: 0
        case .invalid: 64
        case .rejected: 65
        case .unavailable: 69
        case .ioFailure, .unconfirmed, .partial: 74
        case .busy, .noRequest: 75
        case .denied, .needsApproval, .unidentified: 77
        case .disabled: 78
        }
    }
}
