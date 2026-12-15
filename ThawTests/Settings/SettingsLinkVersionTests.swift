//
//  SettingsLinkVersionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The settings process runs only against a host that names its own link version (#428).
@Suite("Settings link version", .serialized, .scratchDefaults)
@MainActor
struct SettingsLinkVersionTests {
    private typealias Version = SettingsLinkVersion

    // MARK: The decision, on arguments

    @Test("The link is at version 4 and names it as a flag and its value")
    func versionIsFour() {
        #expect(Version.current == 4)
        #expect(Version.argument == "--link-version")
        #expect(Version.arguments() == ["--link-version", "4"])
        #expect(Version.arguments(version: 7) == ["--link-version", "7"])
    }

    @Test("A process runs only when the flag is there and names its own version")
    func decidesOnTheFlag() {
        let pane = ["--settings", "About"]
        #expect(Version.decide(arguments: pane) == .refuse(.missing), "an older host passes no flag")
        #expect(Version.decide(arguments: pane + ["--link-version", "4"]) == .run)
        #expect(Version.decide(arguments: pane + ["--link-version", "3"]) == .refuse(.mismatch), "the previous version lacks profile review routing")
        #expect(Version.decide(arguments: pane + ["--link-version", "5"]) == .refuse(.mismatch), "a higher version")
        #expect(Version.decide(arguments: pane + ["--link-version", "4"], ownVersion: 3) == .refuse(.mismatch))
        #expect(Version.decide(arguments: pane + ["--link-version", "2"], ownVersion: 2) == .run)
        #expect(Version.decide(arguments: pane + ["--link-version", "1"], ownVersion: 2) == .refuse(.mismatch))
    }

    @Test("A flag with no value, or one that isn't written exactly as the version is, is a mismatch")
    func malformedValuesAreMismatches() {
        #expect(Version.decide(arguments: ["--settings", "About", "--link-version"]) == .refuse(.mismatch))
        for value in ["", "x", "1x", "01", "+1", " 1", "1.0", "--link-version"] {
            #expect(Version.decide(arguments: ["--link-version", value]) == .refuse(.mismatch), "value \(value)")
        }
    }

    @Test("The first flag decides, since the host's own comes before the testing arguments it forwards")
    func firstFlagDecides() {
        #expect(Version.decide(arguments: ["--link-version", "4", "--link-version", "2"]) == .run)
        #expect(Version.decide(arguments: ["--link-version", "2", "--link-version", "4"]) == .refuse(.mismatch))
    }

    @Test("A refusal is logged by a fixed name")
    func reasonsHaveFixedNames() {
        #expect(Version.Reason.missing.logToken == "link-version-missing")
        #expect(Version.Reason.mismatch.logToken == "link-version-mismatch")
    }

    // MARK: The host

    @Test("The host names the version after the pane and before the testing arguments, and the process runs on what it names")
    func hostNamesTheVersion() throws {
        let child = FakeSettingsChild()
        let testing = [TestingLaunchOptions.noItemCaptureArgument, "YES"]
        let host = SettingsProcessHost(
            app: Self.app(),
            isEnabled: { true },
            launch: { try child.launch(arguments: $0, onEnd: $1) },
            childArguments: testing
        )
        #expect(host.show(pane: "About", simpleMode: false))
        let arguments = try #require(child.launches.first).arguments
        #expect(arguments == ["--settings", "About", "--link-version", "4"] + testing)
        #expect(Version.decide(arguments: arguments) == .run)
        #expect(SettingsProcessRoute.launchPane(in: arguments) == "About")
    }

    @Test("A process that refuses the version exits 77 and the pane opens in the app, once, with no second try")
    func refusalReachesTheFallback() async throws {
        var openedInApp = [String]()
        let child = FakeSettingsChild()
        let host = SettingsProcessHost(
            app: Self.app(openInApp: { openedInApp.append($0) }),
            isEnabled: { true },
            launch: { try child.launch(arguments: $0, onEnd: $1) },
            childArguments: []
        )
        #expect(host.show(pane: "About", simpleMode: false))
        let launched = try #require(child.launches.first)
        // The same launch, as a process built at another version would see it.
        var stale = launched.arguments
        let index = try #require(stale.firstIndex(of: Version.argument))
        stale[index + 1] = "0"
        #expect(Version.decide(arguments: stale) == .refuse(.mismatch))

        launched.onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { openedInApp == ["About"] })
        #expect(!host.show(pane: "About", simpleMode: false), "latched: no second doomed process")
        #expect(child.launches.count == 1)
    }

    // MARK: The entry point

    @Test("The settings process decides on the version after the parent check and before anything else starts")
    func entryPointDecidesAfterParentAuth() throws {
        let source = try Self.source("Thaw/App/ThawApp.swift")
        let branchStart = try #require(source.range(of: "SettingsProcessApp.isRequested {"))
        let branch = String(source[branchStart.upperBound...])
        let end = try #require(branch.range(of: "SettingsProcessApp.main()"))
        let body = String(branch[..<end.lowerBound])

        let parent = try #require(body.range(of: "SettingsProcessParentAuth.verifyLiveParent()"))
        let decide = try #require(body.range(of: "SettingsLinkVersion.decide(arguments: ProcessInfo.processInfo.arguments)"))
        let log = try #require(body.range(of: "SettingsLinkVersion.logRefusal(reason)"))
        let exit = try #require(body.range(of: "exit(EX_NOPERM)", range: decide.upperBound ..< body.endIndex))
        let tips = try #require(body.range(of: "FeatureTips.configureAtLaunch()"))
        #expect(parent.lowerBound < decide.lowerBound, "the parent is checked first")
        #expect(decide.lowerBound < log.lowerBound && log.lowerBound < exit.lowerBound, "refuse, log, exit 77")
        #expect(exit.lowerBound < tips.lowerBound, "TipKit starts only after the version is accepted")
        // The whole check, not just its parts: the exit is inside the `if`, and nothing is added to the condition.
        let collapsed = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let check = "if case let .refuse(reason) = SettingsLinkVersion.decide(arguments: ProcessInfo.processInfo.arguments) "
            + "{ SettingsLinkVersion.logRefusal(reason) exit(EX_NOPERM) }"
        #expect(collapsed.contains(check))
    }

    // MARK: Helpers

    private static func app(openInApp: @escaping (String) -> Void = { _ in }) -> SettingsProcessHost.AppSide {
        SettingsProcessHost.AppSide(
            reloadSettings: {},
            openInApp: openInApp,
            pageChanged: { _ in },
            quit: {}
        )
    }

    private static func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent(relativePath)
        try #require(FileManager.default.fileExists(atPath: url.path), "\(relativePath) is missing")
        return try String(contentsOf: url, encoding: .utf8)
    }
}
