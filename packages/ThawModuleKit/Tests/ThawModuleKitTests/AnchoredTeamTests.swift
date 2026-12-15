//
//  AnchoredTeamTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Security
import Testing
@testable import ThawModuleKit

/// A running host counts only once its code checks out for its team, at its bundle's place, with its
/// identifier, and a module believes its own signature only once its running code checks out.
@Suite("Anchored team")
struct AnchoredTeamTests {
    private let team = "TEAM123456"
    private let identifier = "com.example.rebrab.dev"
    private let bundle = URL(fileURLWithPath: "/tmp/candidate/Rebrab.app")

    private var info: [String: Any] {
        [kSecCodeInfoTeamIdentifier as String: team, kSecCodeInfoIdentifier as String: identifier]
    }

    /// What the host check decides from what a running process's code reads.
    private func check(
        validity: OSStatus = errSecSuccess,
        info: [String: Any]?? = nil,
        teamValidity: OSStatus? = errSecSuccess,
        path: URL?? = nil,
        bundleURL: URL?? = nil,
        bundleIdentifier: String?? = nil
    ) -> AnchoredTeam.Check {
        AnchoredTeam.hostCheck(
            validity: validity,
            info: { info ?? self.info },
            teamValidity: { _ in teamValidity },
            path: { path ?? bundle },
            bundleURL: bundleURL ?? bundle,
            bundleIdentifier: bundleIdentifier ?? identifier
        )
    }

    @Test("A host whose code checks out for its team, at its bundle's place and with its identifier, counts")
    func hostChecksOut() {
        #expect(check() == .anchored(team: team))
    }

    @Test("A host is refused when its code or its team doesn't check out, and says why")
    func hostSignatureRefused() {
        #expect(check(validity: errSecCSSignatureFailed) == .refused("its signature doesn't check out (\(errSecCSSignatureFailed))"))
        #expect(check(info: .some(nil)) == .refused("its signature can't be read"))
        #expect(check(info: [kSecCodeInfoIdentifier as String: identifier]) == .refused("it is signed without a team"))
        #expect(check(teamValidity: nil) == .refused("its team isn't a team ID"))
        #expect(check(teamValidity: errSecCSReqFailed) == .refused("its signature doesn't check out for its team (\(errSecCSReqFailed))"))
    }

    @Test("Code that checks out elsewhere than the host app's place, or nowhere that can be read, is refused")
    func wrongPlaceRefused() {
        let elsewhere = URL(fileURLWithPath: "/Applications/Rebrab Dev.app")
        let place = AnchoredTeam.Check.refused("the code that checked out isn't the app at its bundle's place")
        #expect(check(path: elsewhere) == place)
        #expect(check(path: .some(nil)) == place)
        #expect(check(path: bundle.appending(path: "Contents/Library/Modules/Triggers.app")) == place)
    }

    @Test("Code signed with another identifier than the host app's is refused")
    func wrongIdentifierRefused() {
        let other = [kSecCodeInfoTeamIdentifier as String: team, kSecCodeInfoIdentifier as String: "com.example.other"]
        #expect(check(info: other) == .refused("its signature names another identifier"))
        #expect(check(info: [kSecCodeInfoTeamIdentifier as String: team]) == .refused("its signature names another identifier"))
        #expect(check(bundleIdentifier: "com.example.other") == .refused("its signature names another identifier"))
    }

    @Test("The host app's place matches through a symbolic link, either way")
    func symlinkedPlaceCounts() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "AnchoredTeamTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let real = base.appending(path: "Real.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let link = base.appending(path: "Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(check(path: real, bundleURL: link) == .anchored(team: team))
        #expect(check(path: link, bundleURL: real) == .anchored(team: team))
        #expect(check(path: base.appending(path: "Other.app"), bundleURL: link) == .refused("the code that checked out isn't the app at its bundle's place"))
    }

    @Test("Nothing more is read than the answer needs: no signing information for invalid code, no place unless one is asked for")
    func readsOnlyWhatItNeeds() {
        var reads: [String] = []
        let refused = AnchoredTeam.hostCheck(
            validity: errSecCSSignatureFailed,
            info: { reads.append("info"); return info },
            teamValidity: { _ in reads.append("team"); return errSecSuccess },
            path: { reads.append("path"); return bundle },
            bundleURL: bundle,
            bundleIdentifier: identifier
        )
        #expect(refused != .anchored(team: team))
        #expect(reads.isEmpty)
        let anchored = AnchoredTeam.hostCheck(
            validity: errSecSuccess,
            info: { reads.append("info"); return info },
            teamValidity: { _ in reads.append("team"); return errSecSuccess },
            path: { reads.append("path"); return nil },
            bundleURL: nil,
            bundleIdentifier: nil
        )
        #expect(anchored == .anchored(team: team))
        #expect(reads == ["info", "team"])
    }

    @Test("A module asks whether its running code checks out, and code that fails is unverified")
    func ownSigningAsksValidity() {
        var asked = 0
        #expect(AnchoredTeam.ofThisProcess(isValid: { _ in asked += 1; return false }) == .unverified)
        #expect(asked == 1)
    }
}
