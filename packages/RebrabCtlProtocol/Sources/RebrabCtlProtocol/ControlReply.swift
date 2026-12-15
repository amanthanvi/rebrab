//
//  ControlReply.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A terminal decision for one request. Both ends supply the requirement from the
/// command they handled. A reply cannot choose its own success condition.
public struct ControlReply: Equatable, Sendable {
    public enum Requirement: Sendable {
        case authorize
        case approvalRequired
        case noApprovalRequired
        /// Restore requires the trusted team signature. A user grant cannot substitute for it.
        case teamSignedCLI

        fileprivate func accepts(_ approval: Approval, _ outcome: Outcome, _ reason: DenialReason?) -> Bool {
            if reason == .teamSignedCLI || (self == .teamSignedCLI && outcome == .denied) {
                return self == .teamSignedCLI && reason == .teamSignedCLI && approval == .denied && outcome == .denied
            }
            let permitted: Approval = self == .noApprovalRequired || self == .teamSignedCLI ? .notRequired : .approved
            switch outcome {
            case .granted:
                return self == .authorize && approval == .approved
            case .applied, .partial:
                return self != .authorize && approval == permitted
            case .unconfirmed, .ioFailure:
                // Both authorize and an ordinary command can prompt and write a grant.
                // If that write cannot be verified, the action must not start.
                return approval == permitted || (permitted == .approved && approval == .notEvaluated)
            case .denied:
                return permitted == .approved && approval == .denied
            case .needsApproval:
                return permitted == .approved && approval == .notEvaluated
            case .invalid, .unidentified, .noRequest:
                return approval == .notEvaluated
            case .disabled, .busy, .unavailable, .rejected:
                // A command can be stopped before approval or at a later handoff.
                return approval == .notEvaluated || approval == permitted
            }
        }
    }

    public enum Approval: String, Sendable {
        case notRequired = "not-required"
        case approved = "approved"
        case denied = "denied"
        case notEvaluated = "not-evaluated"
    }

    /// If a change may have taken effect, including a grant write, report partial,
    /// unconfirmed or ioFailure even if a later check would ordinarily refuse the request.
    public enum Outcome: String, Sendable {
        /// The host verified that the grant is effective for this sender.
        case granted = "granted"
        /// The host confirmed completion or verified the requested state already held.
        case applied = "applied"
        case invalid = "invalid"
        case rejected = "rejected"
        case unavailable = "unavailable"
        case ioFailure = "io-failure"
        /// The server refused the request before any effect.
        case busy = "busy"
        /// The server confirmed that no request matched this connection.
        case noRequest = "no-request"
        case unconfirmed = "unconfirmed"
        case partial = "partial"
        case denied = "denied"
        case needsApproval = "needs-approval"
        case unidentified = "unidentified"
        case disabled = "disabled"
    }

    public enum DenialReason: String, Sendable {
        case noAnswer = "no-answer"
        case teamSignedCLI = "team-signed-cli"
        case interpreter = "interpreter"
        case cooldown = "cooldown"
        case backoff = "backoff"
    }

    /// Includes the final LF.
    public static let maximumBytes = 512
    public let approval: Approval
    public let outcome: Outcome
    public let reason: DenialReason?

    public init?(for requirement: Requirement, approval: Approval, outcome: Outcome, reason: DenialReason? = nil) {
        guard requirement.accepts(approval, outcome, reason), reason == nil || outcome == .denied else { return nil }
        self.approval = approval
        self.outcome = outcome
        self.reason = reason
    }

    init?(decoding data: Data, for requirement: Requirement) {
        guard let fields = ControlLine.fields(in: data, limit: Self.maximumBytes),
              (2...3).contains(fields.count),
              let approval = Approval(rawValue: fields[0]),
              let outcome = Outcome(rawValue: fields[1])
        else { return nil }
        if fields.count == 3 {
            guard let reason = DenialReason(rawValue: fields[2]) else { return nil }
            self.init(for: requirement, approval: approval, outcome: outcome, reason: reason)
        } else {
            self.init(for: requirement, approval: approval, outcome: outcome)
        }
    }

    /// One LF-terminated ASCII line with the version, approval, outcome and optional denial reason.
    public var encoded: Data {
        let detail = reason.map { " \($0.rawValue)" } ?? ""
        return Data("\(ControlLine.prefix)\(approval.rawValue) \(outcome.rawValue)\(detail)\n".utf8)
    }
}
