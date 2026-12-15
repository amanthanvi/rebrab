//
//  ControlResultTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import RebrabCtlProtocol
import Testing

struct ControlResultTests {
    private let caution = "Check the current state before repeating the command."

    @Test("Local failures identify when the command definitely was not sent")
    func notSent() {
        let cases: [(ControlResult.SendFailure, Int32, String)] = [
            (.usage, 64, "Invalid command or arguments."),
            (.notRunning, 69, "Rebrab is not running."),
            (.incompatibleBuild, 69, "This build of Rebrab does not support command results."),
            (.malformedGreeting, 69, "Invalid greeting."),
            (.ioFailure, 69, "Connection failed."),
            (.busy, 75, "Rebrab is busy."),
            (.greetingTimeout, 75, "Timed out waiting for the greeting."),
            (.listenerMismatch, 77, "Could not verify the running app."),
        ]
        for (failure, code, explanation) in cases {
            let result = ControlResult.notSent(failure)
            #expect(result.exitCode == code)
            #expect(result.message == "approval=unknown outcome=unknown Command not sent. \(explanation)")
        }
    }

    @Test("A failure after possible delivery never implies a toggle is safe to repeat")
    func unconfirmed() {
        let cases: [(ControlResult.ReplyFailure, String)] = [
            (.timeout, "Timed out waiting for the reply."),
            (.ioFailure, "Could not read the reply."),
            (.malformedReply, "Invalid reply."),
        ]
        for (failure, explanation) in cases {
            let result = ControlResult.unconfirmed(failure)
            #expect(result.exitCode == 74)
            #expect(result.message == "approval=unknown outcome=unknown \(explanation) \(caution)")
        }
    }

    @Test("Uncertain grants and actions preserve the reported approval and require a state check")
    func possibleEffects() {
        let cases: [(ControlReply.Requirement, String, [String])] = [
            (.authorize, "not-evaluated", ["unconfirmed", "io-failure"]),
            (.authorize, "approved", ["unconfirmed", "io-failure"]),
            (.approvalRequired, "not-evaluated", ["unconfirmed", "io-failure"]),
            (.approvalRequired, "approved", ["partial", "unconfirmed", "io-failure"]),
            (.noApprovalRequired, "not-required", ["partial", "unconfirmed", "io-failure"]),
            (.teamSignedCLI, "not-required", ["partial", "unconfirmed", "io-failure"]),
        ]
        for (requirement, approval, outcomes) in cases {
            for outcome in outcomes {
                let line = Data("REBRABCTL 1 \(approval) \(outcome)\n".utf8)
                let result = ControlResult(decoding: line, for: requirement)
                #expect(result.exitCode == 74)
                #expect(result.message == "approval=\(approval) outcome=\(outcome) \(caution)")
            }
        }
    }

    @Test("The client prints fixed approval and effect fields and distinguishes temporary failures")
    func output() {
        let cases: [(ControlReply.Requirement, String, String)] = [
            (.authorize, "approved granted", "approval=approved outcome=granted"),
            (.approvalRequired, "approved applied", "approval=approved outcome=applied"),
            (.noApprovalRequired, "not-required applied", "approval=not-required outcome=applied"),
            (.approvalRequired, "not-evaluated invalid", "approval=not-evaluated outcome=invalid"),
            (.approvalRequired, "approved rejected", "approval=approved outcome=rejected"),
            (.approvalRequired, "approved unavailable", "approval=approved outcome=unavailable"),
            (.approvalRequired, "not-evaluated busy", "approval=not-evaluated outcome=busy The command did not run."),
            (.approvalRequired, "approved busy", "approval=approved outcome=busy The command did not run."),
            (.approvalRequired, "not-evaluated no-request", "approval=not-evaluated outcome=no-request The command did not run."),
            (.approvalRequired, "denied denied", "approval=denied outcome=denied"),
            (.approvalRequired, "not-evaluated needs-approval", "approval=not-evaluated outcome=needs-approval"),
            (.approvalRequired, "not-evaluated unidentified", "approval=not-evaluated outcome=unidentified"),
            (.approvalRequired, "approved disabled", "approval=approved outcome=disabled"),
        ]
        for (requirement, fields, expected) in cases {
            let line = Data("REBRABCTL 1 \(fields)\n".utf8)
            let result = ControlResult(decoding: line, for: requirement)
            #expect(result.message == expected)
        }
    }

    @Test("Unknown, nonterminal and conflicting fields never complete a command")
    func invalidFields() {
        for fields in [
            "", "approved", "applied", "approved approved", "approved done",
            "approved sent", "approved dispatched", "approved queued", "approved accepted",
            "approved unknown", "unknown applied", "denied granted", "approved applied denied",
            "approved applied no-answer", "approved applied applied", "approved applied partial",
            "denied denied arbitrary", "denied denied release-build", "denied denied cooldown backoff", "approved  applied",
            " approved applied", "approved applied ", "APPROVED applied",
        ] {
            expectMalformed(Data("REBRABCTL 1 \(fields)\n".utf8))
        }
    }

    @Test("The client rejects extra lines, missing terminators and untrusted bytes without echoing them")
    func invalidFrames() {
        let good = "REBRABCTL 1 approved applied\n"
        for bad in [
            "", "\n", String(good.dropLast()), " " + good, good + good, good + "denied\n",
            "approved applied\n", "REBRABCTL 2 approved applied\n", "REBRABCTL 01 approved applied\n",
            "REBRABCTL 1 approved applied\r\n", "REBRABCTL 1 approved\tapplied\n",
            "REBRABCTL 1 approved applied\0denied\n", "REBRABCTL 1 denied denied \u{1B}[2J\n",
            "REBRABCTL 1 approved applied\u{202E}\n", "REBRABCTL 1 denied denied /private/name\n",
        ] {
            expectMalformed(Data(bad.utf8))
        }
        expectMalformed(Data(good.dropLast().utf8) + Data([0xFF, 0x0A]))
    }

    @Test("The line limit counts bytes including LF and cannot turn a valid prefix into success")
    func limits() {
        #expect(ControlReply.maximumBytes == 512)
        let prefix = Data("REBRABCTL 1 approved applied\n".utf8)
        for length in [511, 512, 513, 65536] {
            expectMalformed(prefix + Data(repeating: 0x0A, count: length - prefix.count))
        }
    }

    private func expectMalformed(_ bytes: Data) {
        let result = ControlResult(decoding: bytes, for: .approvalRequired)
        #expect(result == .unconfirmed(.malformedReply))
        #expect(result.exitCode == 74)
        #expect(result.message == "approval=unknown outcome=unknown Invalid reply. \(caution)")
    }
}
