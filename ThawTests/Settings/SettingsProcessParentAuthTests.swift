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

    @Test("Signed build accepts a live same-team same-bundle same-user parent over a pipe")
    func signedBuildAcceptsSameTeamSameBundleSameUserLiveParent() {
        let decision = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .team("3SW53F7NYJ"),
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: nil,
            parentAnchoredCheck: { .anchored(team: "3SW53F7NYJ") },
            parentExecutableURL: { nil },
            parentCodeHash: { nil }
        )
        #expect(decision == .allow(4200))
    }

    @Test("Signed build refuses different team, wrong bundle, or unanchored parent")
    func signedBuildRefusesDifferentTeamOtherBundleOrUnanchoredParent() {
        let wrongTeam = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .team("3SW53F7NYJ"),
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: nil,
            parentAnchoredCheck: { .anchored(team: "OTHER12345") },
            parentExecutableURL: { Self.ownExecutable },
            parentCodeHash: { Self.hashA }
        )
        let refused = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .team("3SW53F7NYJ"),
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: nil,
            parentAnchoredCheck: { .refused("its signature names another identifier") },
            parentExecutableURL: { Self.ownExecutable },
            parentCodeHash: { Self.hashA }
        )
        #expect(wrongTeam == .refuse(.parentSignatureRefused))
        #expect(refused == .refuse(.parentSignatureRefused))
    }

    @Test("Refuses launchd-reparented or exited parent during double-getppid bracket")
    func refusesLaunchdReparentedOrExitedParentDuringBracket() {
        let launchdParent = SettingsProcessParentAuth.decide(
            ppidBefore: 1,
            ppidAfter: 1,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .team("3SW53F7NYJ"),
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: nil,
            parentAnchoredCheck: { .anchored(team: "3SW53F7NYJ") },
            parentExecutableURL: { nil },
            parentCodeHash: { nil }
        )
        let reparentedMidCheck = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 1,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .team("3SW53F7NYJ"),
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: nil,
            parentAnchoredCheck: { .anchored(team: "3SW53F7NYJ") },
            parentExecutableURL: { nil },
            parentCodeHash: { nil }
        )
        #expect(launchdParent == .refuse(.parentIsLaunchdOrInvalid))
        #expect(reparentedMidCheck == .refuse(.parentChangedDuringCheck))
    }

    @Test("Refuses non-pipe stdin and different UID")
    func refusesNonPipeStdinAndDifferentUID() {
        let notPipe = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: false,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .team("3SW53F7NYJ"),
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: nil,
            parentAnchoredCheck: { .anchored(team: "3SW53F7NYJ") },
            parentExecutableURL: { nil },
            parentCodeHash: { nil }
        )
        let wrongUID = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 502,
            ownSigning: .team("3SW53F7NYJ"),
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: nil,
            parentAnchoredCheck: { .anchored(team: "3SW53F7NYJ") },
            parentExecutableURL: { nil },
            parentCodeHash: { nil }
        )
        #expect(notPipe == .refuse(.stdinNotPipe))
        #expect(wrongUID == .refuse(.parentDifferentUID))
    }

    @Test("Unverified own signature fails closed")
    func unverifiedOwnSignatureFailsClosed() {
        let decision = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .unverified,
            ownBundleID: "com.amanthanvi.rebrab",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: Self.hashA,
            parentAnchoredCheck: { .anchored(team: "3SW53F7NYJ") },
            parentExecutableURL: { Self.ownExecutable },
            parentCodeHash: { Self.hashA }
        )
        #expect(decision == .refuse(.ownSignatureUnverified))
    }

    @Test("Ad-hoc / teamless build requires both matching executable and non-empty matching validated code hash")
    func adHocBuildRequiresBothExecutableMatchAndValidatedCodeHash() {
        let allowed = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .noTeam,
            ownBundleID: "com.amanthanvi.rebrab-test",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: Self.hashA,
            parentAnchoredCheck: { .refused("no team") },
            parentExecutableURL: { Self.ownExecutable },
            parentCodeHash: { Self.hashA },
            samePlace: { $0.path == $1.path }
        )
        let missingOwnHash = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .noTeam,
            ownBundleID: "com.amanthanvi.rebrab-test",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: nil,
            parentAnchoredCheck: { .refused("no team") },
            parentExecutableURL: { Self.ownExecutable },
            parentCodeHash: { Self.hashA },
            samePlace: { $0.path == $1.path }
        )
        let mismatchedHash = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .noTeam,
            ownBundleID: "com.amanthanvi.rebrab-test",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: Self.hashA,
            parentAnchoredCheck: { .refused("no team") },
            parentExecutableURL: { Self.ownExecutable },
            parentCodeHash: { Self.hashB },
            samePlace: { $0.path == $1.path }
        )
        let wrongExec = SettingsProcessParentAuth.decide(
            ppidBefore: 4200,
            ppidAfter: 4200,
            stdinIsFIFO: true,
            ownUID: 501,
            parentUID: 501,
            ownSigning: .noTeam,
            ownBundleID: "com.amanthanvi.rebrab-test",
            ownExecutableURL: Self.ownExecutable,
            ownCodeHash: Self.hashA,
            parentAnchoredCheck: { .refused("no team") },
            parentExecutableURL: { Self.otherExecutable },
            parentCodeHash: { Self.hashA },
            samePlace: { $0.path == $1.path }
        )

        #expect(allowed == .allow(4200))
        #expect(missingOwnHash == .refuse(.codeHashMismatchOrMissing))
        #expect(mismatchedHash == .refuse(.codeHashMismatchOrMissing))
        #expect(wrongExec == .refuse(.parentExecutableMismatch))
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

    @Test("ThawEntryPoint authenticates the parent before TipKit and SettingsProcessApp.main")
    func thawEntryPointAuthenticatesParentBeforeTipKitAndSettingsApp() throws {
        let url = Self.repositoryRoot.appendingPathComponent("Thaw/App/ThawApp.swift")
        let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        let settingsBranch = try #require(lines.firstIndex { $0.contains("SettingsProcessApp.isRequested") })
        let authCall = try #require(lines.firstIndex { $0.contains("SettingsProcessParentAuth.verifyLiveParent()") })
        let exitNoPerm = try #require(lines.firstIndex { $0.contains("exit(EX_NOPERM)") })
        let settingsMain = try #require(lines.firstIndex { $0.contains("SettingsProcessApp.main()") })
        let tipKitAfterAuth = try #require(
            lines[authCall ..< settingsMain].firstIndex { $0.contains("FeatureTips.configureAtLaunch()") },
            "FeatureTips.configureAtLaunch() must run inside the Settings branch after parent authentication"
        )
        // No FeatureTips.configureAtLaunch() may precede SettingsProcessApp.isRequested.
        #expect(!lines[0 ..< settingsBranch].contains { $0.contains("FeatureTips.configureAtLaunch()") })
        // The refusal is the whole guard: it exits 77 and nothing else.
        let collapsed = lines.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(collapsed.contains("guard let hostPID = SettingsProcessParentAuth.verifyLiveParent() else { exit(EX_NOPERM) }"))
        #expect(settingsBranch < authCall)
        #expect(authCall < exitNoPerm)
        #expect(exitNoPerm < tipKitAfterAuth)
        #expect(tipKitAfterAuth < settingsMain)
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
