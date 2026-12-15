//
//  ControlReplyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import RebrabCtlProtocol
import Testing

struct ControlReplyTests {
    @Test("Success requires the exact evidence expected by the caller")
    func success() throws {
        let cases: [(ControlReply.Requirement, ControlReply.Approval, ControlReply.Outcome, String)] = [
            (.authorize, .approved, .granted, "approved granted"),
            (.approvalRequired, .approved, .applied, "approved applied"),
            (.noApprovalRequired, .notRequired, .applied, "not-required applied"),
        ]
        for (requirement, approval, outcome, fields) in cases {
            let reply = try #require(ControlReply(for: requirement, approval: approval, outcome: outcome))
            let line = Data("REBRABCTL 1 \(fields)\n".utf8)
            #expect(reply.encoded == line)
            let result = ControlResult(decoding: line, for: requirement)
            #expect(result == .reply(reply))
            #expect(result.exitCode == 0)
        }
    }

    @Test("An approval decision alone cannot confirm an effective grant")
    func authorize() {
        let cases: [(String, Int32)] = [
            ("denied denied", 77),
            ("not-evaluated needs-approval", 77),
            ("not-evaluated unconfirmed", 74),
            ("not-evaluated io-failure", 74),
            ("approved unconfirmed", 74),
            ("approved io-failure", 74),
            ("approved disabled", 78),
        ]
        for (fields, code) in cases {
            let result = ControlResult(decoding: Data("REBRABCTL 1 \(fields)\n".utf8), for: .authorize)
            guard case .reply = result else {
                Issue.record("Expected a terminal reply for \(fields)")
                continue
            }
            #expect(result.exitCode == code)
        }
    }

    @Test("Restore requires a team signature and never prompts for a grant")
    func restore() throws {
        let applied = try #require(ControlReply(for: .teamSignedCLI, approval: .notRequired, outcome: .applied))
        #expect(ControlResult(decoding: applied.encoded, for: .teamSignedCLI).exitCode == 0)
        let denied = try #require(ControlReply(for: .teamSignedCLI, approval: .denied, outcome: .denied, reason: .teamSignedCLI))
        let result = ControlResult(decoding: denied.encoded, for: .teamSignedCLI)
        #expect(result.exitCode == 77)
        #expect(result.message == "approval=denied outcome=denied The command-line tool did not meet the signing requirement.")
        #expect(ControlResult(decoding: denied.encoded, for: .authorize) == .unconfirmed(.malformedReply))
        #expect(ControlReply(for: .teamSignedCLI, approval: .denied, outcome: .denied, reason: .cooldown) == nil)
    }

    @Test("Failures keep approval separate from the effect and preserve sysexits")
    func failures() throws {
        let cases: [(ControlReply.Approval, ControlReply.Outcome, String, Int32)] = [
            (.notEvaluated, .invalid, "not-evaluated invalid", 64),
            (.notEvaluated, .rejected, "not-evaluated rejected", 65),
            (.approved, .rejected, "approved rejected", 65),
            (.notEvaluated, .unavailable, "not-evaluated unavailable", 69),
            (.approved, .unavailable, "approved unavailable", 69),
            (.notEvaluated, .ioFailure, "not-evaluated io-failure", 74),
            (.notEvaluated, .unconfirmed, "not-evaluated unconfirmed", 74),
            (.approved, .ioFailure, "approved io-failure", 74),
            (.notEvaluated, .busy, "not-evaluated busy", 75),
            (.approved, .busy, "approved busy", 75),
            (.notEvaluated, .noRequest, "not-evaluated no-request", 75),
            (.approved, .unconfirmed, "approved unconfirmed", 74),
            (.approved, .partial, "approved partial", 74),
            (.denied, .denied, "denied denied", 77),
            (.notEvaluated, .needsApproval, "not-evaluated needs-approval", 77),
            (.notEvaluated, .unidentified, "not-evaluated unidentified", 77),
            (.notEvaluated, .disabled, "not-evaluated disabled", 78),
            (.approved, .disabled, "approved disabled", 78),
        ]
        for (approval, outcome, fields, code) in cases {
            let reply = try #require(ControlReply(for: .approvalRequired, approval: approval, outcome: outcome))
            let line = Data("REBRABCTL 1 \(fields)\n".utf8)
            #expect(reply.encoded == line)
            #expect(reply.encoded.count <= ControlReply.maximumBytes)
            let result = ControlResult(decoding: line, for: .approvalRequired)
            #expect(result == .reply(reply))
            #expect(result.exitCode == code)
        }
    }

    @Test("A mismatched decision cannot be constructed or accepted from the wire")
    func contradictions() {
        let cases: [(ControlReply.Requirement, ControlReply.Approval, ControlReply.Outcome)] = [
            (.teamSignedCLI, .approved, .applied),
            (.teamSignedCLI, .notEvaluated, .needsApproval),
            (.noApprovalRequired, .notEvaluated, .unconfirmed),
            (.teamSignedCLI, .notEvaluated, .ioFailure),
            (.approvalRequired, .notEvaluated, .partial),
            (.authorize, .approved, .applied),
            (.authorize, .notRequired, .granted),
            (.authorize, .notEvaluated, .granted),
            (.authorize, .denied, .granted),
            (.approvalRequired, .approved, .granted),
            (.approvalRequired, .notRequired, .applied),
            (.approvalRequired, .denied, .applied),
            (.approvalRequired, .notEvaluated, .applied),
            (.approvalRequired, .approved, .denied),
            (.approvalRequired, .denied, .partial),
            (.approvalRequired, .approved, .needsApproval),
            (.approvalRequired, .approved, .unidentified),
            (.approvalRequired, .approved, .invalid),
            (.approvalRequired, .approved, .noRequest),
            (.noApprovalRequired, .approved, .applied),
            (.noApprovalRequired, .approved, .granted),
            (.noApprovalRequired, .notRequired, .granted),
            (.noApprovalRequired, .notRequired, .needsApproval),
        ]
        for (requirement, approval, outcome) in cases {
            #expect(ControlReply(for: requirement, approval: approval, outcome: outcome) == nil)
            let line = Data("REBRABCTL 1 \(approval.rawValue) \(outcome.rawValue)\n".utf8)
            let result = ControlResult(decoding: line, for: requirement)
            #expect(result == .unconfirmed(.malformedReply))
            #expect(result.exitCode == 74)
        }
    }

    @Test("Only fixed reasons for a denial may follow the outcome")
    func reasons() throws {
        let cases: [(ControlReply.DenialReason, String, String)] = [
            (.noAnswer, "no-answer", "The approval request timed out."),
            (.interpreter, "interpreter", "Rebrab cannot approve an interpreter."),
            (.cooldown, "cooldown", "This sender was recently denied."),
            (.backoff, "backoff", "Rebrab has paused approval requests."),
        ]
        for (reason, word, explanation) in cases {
            let line = Data("REBRABCTL 1 denied denied \(word)\n".utf8)
            let reply = try #require(ControlReply(for: .authorize, approval: .denied, outcome: .denied, reason: reason))
            #expect(reply.encoded == line)
            let result = ControlResult(decoding: line, for: .authorize)
            #expect(result == .reply(reply))
            #expect(result.exitCode == 77)
            #expect(result.message == "approval=denied outcome=denied \(explanation)")
            #expect(ControlReply(for: .authorize, approval: .approved, outcome: .granted, reason: reason) == nil)
        }
    }
}
