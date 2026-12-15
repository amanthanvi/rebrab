//
//  NowPlayingAdapterCheckTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying
import Security
import Testing
@testable import Thaw

@MainActor
struct NowPlayingAdapterCheckTests {
    private typealias Signature = NowPlayingAdapterCheck.SelfSignature

    /// The code-directory flags of a Developer ID app (hardened runtime) and of an
    /// unsigned build (ad hoc, linker-signed).
    private static let developerID = SecCodeSignatureFlags.runtime.rawValue
    private static let adHoc = SecCodeSignatureFlags.adhoc.rawValue | 0x0002_0000

    @Test("Running code signed with a team anchors the check to that team")
    func signedWithATeam() {
        let signature = Signature(validity: errSecSuccess, lookup: errSecSuccess, flags: Self.developerID, team: "3SW53F7NYJ")

        #expect(NowPlayingAdapterCheck.decide(signature) == .anchor(team: "3SW53F7NYJ"))
        #expect(!NowPlayingAdapterCheck.check(for: .anchor(team: "3SW53F7NYJ"), bundleID: "com.example.app").isSkipped)
    }

    @Test("Running ad hoc code skips the check")
    func adHoc() {
        let adHoc = Signature(validity: errSecSuccess, lookup: errSecSuccess, flags: Self.adHoc, team: nil)

        #expect(NowPlayingAdapterCheck.decide(adHoc) == .skip)
        #expect(NowPlayingAdapterCheck.check(for: .skip, bundleID: "com.example.app").isSkipped)
    }

    @Test("A signature that can't be read refuses every launch")
    func lookupFailure() throws {
        let unread = Signature(validity: errSecSuccess, lookup: errSecCSInternalError, flags: nil, team: nil)
        let noStatus = Signature(validity: errSecSuccess, lookup: errSecSuccess, flags: nil, team: "3SW53F7NYJ")

        guard case .refuse = NowPlayingAdapterCheck.decide(unread) else {
            Issue.record("expected a refusal")
            return
        }
        guard case .refuse = NowPlayingAdapterCheck.decide(noStatus) else {
            Issue.record("expected a refusal")
            return
        }
        let check = NowPlayingAdapterCheck.check(for: NowPlayingAdapterCheck.decide(unread), bundleID: "com.example.app")
        #expect(!check.isSkipped)
        #expect(throws: AdapterCodeCheckError.self) {
            try check(AdapterCommand(executable: "/usr/bin/perl", arguments: [], environment: [:]))
        }
    }

    @Test("A bundle that no longer matches the running code refuses, even one re-signed ad hoc")
    func mismatch() {
        let changed = Signature(validity: errSecCSStaticCodeChanged, lookup: errSecSuccess, flags: Self.developerID, team: "3SW53F7NYJ")
        // Re-signing the bundle ad hoc after launch makes its flags say ad hoc; the running
        // code no longer matches it, so that must not turn the check off.
        let reSignedAdHoc = Signature(validity: errSecCSStaticCodeChanged, lookup: errSecSuccess, flags: Self.adHoc, team: nil)
        let refusal = NowPlayingAdapterCheck.Decision.refuse(
            "the running app's signature doesn't check out against its bundle (\(errSecCSStaticCodeChanged))"
        )

        #expect(NowPlayingAdapterCheck.decide(changed) == refusal)
        #expect(NowPlayingAdapterCheck.decide(reSignedAdHoc) == refusal)
    }

    @Test("A validated signature without a team, or an app without a bundle ID, refuses")
    func noTeamOrBundleID() throws {
        let noTeam = Signature(validity: errSecSuccess, lookup: errSecSuccess, flags: Self.developerID, team: nil)

        #expect(NowPlayingAdapterCheck.decide(noTeam) == .refuse("the running app's signature has no team"))
        let check = NowPlayingAdapterCheck.check(for: .anchor(team: "3SW53F7NYJ"), bundleID: nil)
        #expect(throws: AdapterCodeCheckError.self) {
            try check(AdapterCommand(executable: "/usr/bin/perl", arguments: [], environment: [:]))
        }
    }

    @Test(
        "An unsigned test host's running code is ad hoc, so this app skips the check",
        .enabled(if: Bundle.main.bundleIdentifier == "com.amanthanvi.rebrab-test")
    )
    func thisUnsignedHostSkips() {
        #expect(NowPlayingAdapterCheck.forThisApp().isSkipped)
    }
}
