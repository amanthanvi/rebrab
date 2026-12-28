//
//  SettingsProcessParentAuthTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

@Suite("Settings process parent authentication")
struct SettingsProcessParentAuthTests {
    private static let ownExecutable = URL(fileURLWithPath: "/Applications/Rebrab.app/Contents/MacOS/Thaw")
    private static let otherExecutable = URL(fileURLWithPath: "/usr/bin/python3")
    private static let hashA = Data([0xAA, 0xBB, 0xCC])
    private static let hashB = Data([0xDD, 0xEE, 0xFF])

    private static var repositoryRoot: URL {
        // ThawTests/Settings/<this file> -> repository root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// The decision for the parent a signed build accepts, with what the caller changes.
    private static func decide(
        ppidBefore: pid_t = 4200,
        ppidAfter: pid_t = 4200,
        stdinIsFIFO: Bool = true,
        parentUID: uid_t = 501,
        ownSigning: AnchoredTeam.OwnSigning = .team("3SW53F7NYJ"),
        ownCodeHash: Data? = nil,
        parentAnchoredCheck: AnchoredTeam.Check = .anchored(team: "3SW53F7NYJ"),
        parentExecutableURL: URL? = nil,
        parentCodeHash: Data? = nil
    ) -> SettingsProcessParentAuth.Decision {
        SettingsProcessParentAuth.decide(
            ppidBefore: ppidBefore,
            ppidAfter: ppidAfter,
            stdinIsFIFO: stdinIsFIFO,
            ownUID: 501,
            parentUID: parentUID,
            ownSigning: ownSigning,
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: ownExecutable,
            ownCodeHash: ownCodeHash,
            parentAnchoredCheck: { parentAnchoredCheck },
            parentExecutableURL: { parentExecutableURL },
            parentCodeHash: { parentCodeHash }
        )
    }

    /// The decision for the parent an ad-hoc build accepts, with what the caller changes.
    private static func decideAdHoc(
        ownCodeHash: Data? = hashA,
        parentExecutableURL: URL = ownExecutable,
        parentCodeHash: Data = hashA
    ) -> SettingsProcessParentAuth.Decision {
        SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .noTeam,
            ownBundleID: "com.amanthanvi.rebrab-test",
            ownExecutableURL: ownExecutable,
            ownCodeHash: ownCodeHash,
            parentAnchoredCheck: { .refused("no team") },
            parentExecutableURL: { parentExecutableURL },
            parentCodeHash: { parentCodeHash },
            samePlace: { $0.path == $1.path }
        )
    }

    @Test("Signed build accepts a live same-team same-bundle same-user parent over a pipe")
    func signedBuildAcceptsSameTeamSameBundleSameUserLiveParent() {
        #expect(Self.decide() == .allow(4200))
    }

    @Test("Signed build refuses different team, wrong bundle, or unanchored parent")
    func signedBuildRefusesDifferentTeamOtherBundleOrUnanchoredParent() {
        // Each has a matching executable and code hash, which never rescue a bad signature.
        let wrongTeam = Self.decide(
            parentAnchoredCheck: .anchored(team: "OTHER12345"), parentExecutableURL: Self.ownExecutable, parentCodeHash: Self.hashA
        )
        let refused = Self.decide(
            parentAnchoredCheck: .refused("its signature names another identifier"),
            parentExecutableURL: Self.ownExecutable, parentCodeHash: Self.hashA
        )
        #expect(wrongTeam == .refuse(.parentSignatureRefused))
        #expect(refused == .refuse(.parentSignatureRefused))
    }

    @Test("Refuses launchd-reparented or exited parent during double-getppid bracket")
    func refusesLaunchdReparentedOrExitedParentDuringBracket() {
        #expect(Self.decide(ppidBefore: 1, ppidAfter: 1) == .refuse(.parentIsLaunchdOrInvalid))
        #expect(Self.decide(ppidAfter: 1) == .refuse(.parentChangedDuringCheck))
    }

    @Test("Refuses non-pipe stdin and different UID")
    func refusesNonPipeStdinAndDifferentUID() {
        #expect(Self.decide(stdinIsFIFO: false) == .refuse(.stdinNotPipe))
        #expect(Self.decide(parentUID: 502) == .refuse(.parentDifferentUID))
    }

    @Test("Unverified own signature fails closed")
    func unverifiedOwnSignatureFailsClosed() {
        let decision = Self.decide(
            ownSigning: .unverified, ownCodeHash: Self.hashA, parentExecutableURL: Self.ownExecutable, parentCodeHash: Self.hashA
        )
        #expect(decision == .refuse(.ownSignatureUnverified))
    }

    @Test("Ad-hoc / teamless build requires both matching executable and non-empty matching validated code hash")
    func adHocBuildRequiresBothExecutableMatchAndValidatedCodeHash() {
        #expect(Self.decideAdHoc() == .allow(4200))
        #expect(Self.decideAdHoc(ownCodeHash: nil) == .refuse(.codeHashMismatchOrMissing))
        #expect(Self.decideAdHoc(parentCodeHash: Self.hashB) == .refuse(.codeHashMismatchOrMissing))
        #expect(Self.decideAdHoc(parentExecutableURL: Self.otherExecutable) == .refuse(.parentExecutableMismatch))
    }

    @Test("Linker-signed fallback admits only teamless linker-signed builds and never when a team ID is present")
    func linkerSignedFallbackNeverAdmitsTeamPresentBuilds() {
        #expect(
            SettingsProcessParentAuth.classifyLinkerSignedFallback(
                teamIdentifier: nil,
                flags: SettingsProcessParentAuth.linkerSignedFlag,
                codeOnlyValid: true
            ) == .noTeam
        )
        // Carbon #2: a tampered signed app with any team ID must remain .unverified.
        #expect(
            SettingsProcessParentAuth.classifyLinkerSignedFallback(
                teamIdentifier: "3SW53F7NYJ",
                flags: SettingsProcessParentAuth.linkerSignedFlag,
                codeOnlyValid: true
            ) == .unverified
        )
        // Missing linker-signed flag must remain .unverified.
        #expect(
            SettingsProcessParentAuth.classifyLinkerSignedFallback(
                teamIdentifier: nil,
                flags: 0,
                codeOnlyValid: true
            ) == .unverified
        )
        // Failed Mach-O code validity must remain .unverified.
        #expect(
            SettingsProcessParentAuth.classifyLinkerSignedFallback(
                teamIdentifier: nil,
                flags: SettingsProcessParentAuth.linkerSignedFlag,
                codeOnlyValid: false
            ) == .unverified
        )
    }

    @Test("ThawEntryPoint refuses an unverified parent with exit 77 alone, and sets TipKit up no earlier than its Settings branch")
    func entryPointRefusalIsTheWholeGuard() throws {
        let url = Self.repositoryRoot.appendingPathComponent("Thaw/App/ThawApp.swift")
        let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        let settingsBranch = try #require(lines.firstIndex { $0.contains("SettingsProcessApp.isRequested") })
        // No FeatureTips.configureAtLaunch() may precede SettingsProcessApp.isRequested.
        #expect(!lines[0 ..< settingsBranch].contains { $0.contains("FeatureTips.configureAtLaunch()") })
        // The refusal is the whole guard: it exits 77 and nothing else.
        let collapsed = lines.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(collapsed.contains("guard let hostPID = SettingsProcessParentAuth.verifyLiveParent() else { exit(EX_NOPERM) }"))
    }

    @Test("Live identity gathering recognizes the current test host process (including CODE_SIGNING_ALLOWED=NO)")
    func liveIdentityGatheringRecognizesCurrentTestHostProcess() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let decision = SettingsProcessParentAuth.verifyLiveProcess(
            candidatePID: ownPID,
            afterInspectionPID: { ownPID },
            stdinIsFIFO: true
        )
        #expect(decision == .allow(ownPID))
    }
}
