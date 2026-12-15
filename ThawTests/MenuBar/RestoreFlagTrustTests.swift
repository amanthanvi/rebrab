//
//  RestoreFlagTrustTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
@Suite("Restore flag sender and forward URL trust")
struct RestoreFlagTrustTests {
    private static func sender(
        bundleID: String,
        teamID: String?,
        pid: pid_t?
    ) -> SettingsURISender {
        var sender = SettingsURISender(
            bundleIdentifier: bundleID,
            teamIdentifier: teamID,
            codeHash: nil
        )
        sender.replyAddress = SettingsURISender.ReplyAddress(processIdentifier: pid)
        return sender
    }

    @Test("RestoreFlag accepts both genuine separate non-child senders with matching non-empty team IDs")
    func restoreFlagAcceptsBothGenuineSeparateProcessSenders() {
        let ownBundle = Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab-test"
        let ownPID: pid_t = 5000
        let flagSender = Self.sender(bundleID: ownBundle, teamID: "3SW53F7NYJ", pid: 6001)
        let ctlSender = Self.sender(bundleID: "com.amanthanvi.rebrab.ctl", teamID: "3SW53F7NYJ", pid: 6002)

        #expect(RestoreFlag.isTrusted(
            flagSender,
            ownProcessIdentifier: ownPID,
            parentProcessIdentifier: { _ in 1 },
            ownSigning: { .team("3SW53F7NYJ") }
        ))
        #expect(RestoreFlag.isTrusted(
            ctlSender,
            ownProcessIdentifier: ownPID,
            parentProcessIdentifier: { _ in 42 },
            ownSigning: { .team("3SW53F7NYJ") }
        ))
    }

    @Test("RestoreFlag refuses self-PID, child processes, missing PID, unknown parent, and nil/empty team bypass")
    func restoreFlagRefusesSelfPIDChildPIDAndUnknownParent() {
        let ownBundle = Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab-test"
        let ownPID: pid_t = 5000

        // Self-send (senderPID == ownPID)
        #expect(!RestoreFlag.isTrusted(
            Self.sender(bundleID: ownBundle, teamID: "3SW53F7NYJ", pid: ownPID),
            ownProcessIdentifier: ownPID,
            parentProcessIdentifier: { _ in 1 },
            ownSigning: { .team("3SW53F7NYJ") }
        ))

        // Own child process (e.g., Settings child whose parentPID == ownPID)
        #expect(!RestoreFlag.isTrusted(
            Self.sender(bundleID: ownBundle, teamID: "3SW53F7NYJ", pid: 5001),
            ownProcessIdentifier: ownPID,
            parentProcessIdentifier: { $0 == 5001 ? ownPID : 1 },
            ownSigning: { .team("3SW53F7NYJ") }
        ))

        // Unknown / exited parent PID (fail closed)
        #expect(!RestoreFlag.isTrusted(
            Self.sender(bundleID: ownBundle, teamID: "3SW53F7NYJ", pid: 5002),
            ownProcessIdentifier: ownPID,
            parentProcessIdentifier: { _ in nil },
            ownSigning: { .team("3SW53F7NYJ") }
        ))

        // Missing sender PID
        #expect(!RestoreFlag.isTrusted(
            Self.sender(bundleID: ownBundle, teamID: "3SW53F7NYJ", pid: nil),
            ownProcessIdentifier: ownPID,
            parentProcessIdentifier: { _ in 1 },
            ownSigning: { .team("3SW53F7NYJ") }
        ))

        // Carbon #1: nil == nil or empty == empty team identifier must NEVER admit a sender
        #expect(!RestoreFlag.isTrusted(
            Self.sender(bundleID: "com.amanthanvi.rebrab.ctl", teamID: nil, pid: 6002),
            ownProcessIdentifier: ownPID,
            parentProcessIdentifier: { _ in 1 },
            ownSigning: { .noTeam }
        ))
        #expect(!RestoreFlag.isTrusted(
            Self.sender(bundleID: ownBundle, teamID: "", pid: 6003),
            ownProcessIdentifier: ownPID,
            parentProcessIdentifier: { _ in 1 },
            ownSigning: { .team("") }
        ))
    }

    @Test("RestoreFlag refuses forward URLs carrying extra or duplicate query parameters")
    func restoreFlagRefusesExtraOrDuplicateQueryParameters() throws {
        let own = "com.amanthanvi.rebrab.dev"
        let valid = try #require(URL(string: "rebrab://restore-per-app-hides?build=\(own)"))
        let withCallbackData = try #require(URL(string: "rebrab://restore-per-app-hides?build=\(own)&data=%7B%7D"))
        let duplicateBuild = try #require(URL(string: "rebrab://restore-per-app-hides?build=\(own)&build=\(own)"))
        let wrongScheme = try #require(URL(string: "rebrab-test://restore-per-app-hides?build=\(own)"))

        #expect(RestoreFlag.isForward(valid, toBuild: own))
        #expect(!RestoreFlag.isForward(withCallbackData, toBuild: own))
        #expect(!RestoreFlag.isForward(duplicateBuild, toBuild: own))
        #expect(!RestoreFlag.isForward(wrongScheme, toBuild: own))
    }

    @Test("RestoreFlag derives own team only from verified running code and fails closed through answersForward when unverified")
    func restoreFlagRefusesWhenOwnRunningCodeIsUnverifiedOrTeamless() throws {
        #expect(RestoreFlag.ownTeamIdentifier(from: .team("3SW53F7NYJ")) == "3SW53F7NYJ")
        #expect(RestoreFlag.ownTeamIdentifier(from: .team("")) == nil)
        #expect(RestoreFlag.ownTeamIdentifier(from: .noTeam) == nil)
        #expect(RestoreFlag.ownTeamIdentifier(from: .unverified) == nil)

        let ownBundle = Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab-test"
        let signedSender = Self.sender(bundleID: ownBundle, teamID: "3SW53F7NYJ", pid: 6100)

        // Production isTrusted path with unverified or teamless running code must fail closed.
        #expect(!RestoreFlag.isTrusted(
            signedSender,
            ownProcessIdentifier: 5000,
            parentProcessIdentifier: { _ in 1 },
            ownSigning: { .unverified }
        ))
        #expect(!RestoreFlag.isTrusted(
            signedSender,
            ownProcessIdentifier: 5000,
            parentProcessIdentifier: { _ in 1 },
            ownSigning: { .noTeam }
        ))

        // Production caller `answersForward` -> `isTrusted(sender)` -> `ownTeamIdentifier(from: AnchoredTeam.ofThisProcess())`
        // with a real separate non-child PID (PID 1, parent PID 0): pin literal teams so S1 fails this assertion too.
        let forwardURL = try #require(RestoreFlag.forwardURL(for: ownBundle))
        let foreignSender = Self.sender(bundleID: ownBundle, teamID: "OTHERTEAM1", pid: 1)
        var foreignCallbackRan = false
        let foreignHandled = RestoreFlag.answersForward(forwardURL, sender: foreignSender) {
            foreignCallbackRan = true
        }
        #expect(foreignHandled, "valid forward URL must be recognized even when sender is refused")
        #expect(!foreignCallbackRan, "answersForward must refuse a foreign literal team")

        let expectedTeamSender = Self.sender(bundleID: ownBundle, teamID: "3SW53F7NYJ", pid: 1)
        var expectedTeamCallbackRan = false
        let expectedTeamHandled = RestoreFlag.answersForward(forwardURL, sender: expectedTeamSender) {
            expectedTeamCallbackRan = true
        }
        #expect(expectedTeamHandled, "valid forward URL must be recognized for the project team sender")
        if case .team("3SW53F7NYJ") = AnchoredTeam.ofThisProcess() {
            #expect(expectedTeamCallbackRan, "signed host with matching verified running team accepts literal team")
        } else {
            #expect(
                !expectedTeamCallbackRan,
                "unverified or teamless host must refuse literal 3SW53F7NYJ through live answersForward"
            )
        }
    }
}
