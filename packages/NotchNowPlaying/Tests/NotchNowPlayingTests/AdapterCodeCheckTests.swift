//
//  AdapterCodeCheckTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchNowPlaying
import Security
import Testing

@Suite("AdapterCodeCheck", .serialized)
struct AdapterCodeCheckTests {
    private static let missingFramework = URL(fileURLWithPath: "/nonexistent/MediaRemoteAdapter.framework")

    /// A stream command for `framework`, as `AdapterCommand.stream(framework:)` builds it.
    private func command(executable: String = "/usr/bin/perl", framework: URL?) -> AdapterCommand {
        let arguments = framework.map {
            AdapterCommand.perlPrologue
                + [$0.appending(path: "Resources/mediaremote-adapter.pl").path(percentEncoded: false), $0.path(percentEncoded: false), "stream"]
        } ?? []
        return AdapterCommand(executable: executable, arguments: arguments, environment: AdapterCommand.cleanEnvironment(), framework: framework)
    }

    @Test func theInterpreterMustBeUsrBinPerl() {
        let check = AdapterCodeCheck.signed(team: "3SW53F7NYJ", frameworkIdentifier: "com.example.MediaRemoteAdapter")

        for other in ["/bin/sh", "/usr/bin/perl5.34", "/usr/bin/../bin/perl", "perl"] {
            #expect(throws: AdapterCodeCheckError(subject: "the command", reason: "doesn't run /usr/bin/perl")) {
                try check(command(executable: other, framework: Self.missingFramework))
            }
        }
        // Perl passes, so the check reaches the framework, which isn't there.
        #expect(throws: AdapterCodeCheckError(subject: "MediaRemoteAdapter.framework", reason: "can't be read (-67068)")) {
            try check(command(framework: Self.missingFramework))
        }
    }

    @Test func anInterpreterThatDoesntMatchItsRequirementFails() {
        #expect(throws: AdapterCodeCheckError(subject: "sh", reason: "failed its signature check (-67050)")) {
            try AdapterCodeCheck.validateInterpreter(URL(fileURLWithPath: "/bin/sh"), requirement: #"anchor apple and identifier "com.apple.perl""#)
        }
    }

    @Test func theArgumentsMustRunTheCheckedFrameworksScript() {
        let check = AdapterCodeCheck.signed(team: "3SW53F7NYJ", frameworkIdentifier: "com.example.MediaRemoteAdapter")
        let other = URL(fileURLWithPath: "/tmp/Other.framework")
        let script = AdapterCommand.perlPrologue.count
        var swapped = command(framework: Self.missingFramework)
        swapped.arguments[script] = other.appending(path: "Resources/mediaremote-adapter.pl").path(percentEncoded: false)
        var retargeted = command(framework: Self.missingFramework)
        retargeted.arguments[script + 1] = other.path(percentEncoded: false)
        var withoutPrologue = command(framework: Self.missingFramework)
        withoutPrologue.arguments.removeFirst(script)
        var otherProgram = command(framework: Self.missingFramework)
        otherProgram.arguments[2] = "do shift"
        let refused = AdapterCodeCheckError(subject: "the command", reason: "doesn't run the checked framework's script")

        #expect(throws: refused) { try check(swapped) }
        #expect(throws: refused) { try check(retargeted) }
        #expect(throws: refused) { try check(withoutPrologue) }
        #expect(throws: refused) { try check(otherProgram) }
        #expect(throws: refused) { try check(AdapterCommand(executable: "/usr/bin/perl", arguments: [], environment: [:], framework: Self.missingFramework)) }
    }

    @Test func theEnvironmentMustBeTheCleanOne() {
        let check = AdapterCodeCheck.signed(team: "3SW53F7NYJ", frameworkIdentifier: "com.example.MediaRemoteAdapter")
        let refused = AdapterCodeCheckError(subject: "the command", reason: "doesn't run in the adapter's clean environment")
        var withPERL5OPT = command(framework: Self.missingFramework)
        withPERL5OPT.environment["PERL5OPT"] = "-Mevil"
        var withoutASwitch = command(framework: Self.missingFramework)
        withoutASwitch.environment["NO_PERL_PREPENDTOPATH"] = nil
        var switchOff = command(framework: Self.missingFramework)
        switchOff.environment["NO_PERL_APPENDTOPATH"] = "0"
        var otherPath = command(framework: Self.missingFramework)
        otherPath.environment["PATH"] = "/tmp:/usr/bin:/bin"
        var empty = command(framework: Self.missingFramework)
        empty.environment = [:]

        for unclean in [withPERL5OPT, withoutASwitch, switchOff, otherPath, empty] {
            #expect(throws: refused) { try check(unclean) }
        }
        // The clean one gets past the environment to the framework, which isn't there.
        #expect(throws: AdapterCodeCheckError(subject: "MediaRemoteAdapter.framework", reason: "can't be read (-67068)")) {
            try check(command(framework: Self.missingFramework))
        }
    }

    @Test(.enabled(if: builtFramework != nil, "REBRAB_ADAPTER_FRAMEWORK names no built adapter"))
    func theStreamCommandStartsWithTheArgumentsTheCheckExpects() throws {
        let framework = try #require(Self.builtFramework)
        let built = try #require(AdapterCommand.stream(framework: framework))

        #expect(built.arguments == command(framework: framework).arguments)
        #expect(built.framework == framework)
    }

    @Test func aPassingInterpreterIsValidatedOnceAndAFailingOneEveryTime() throws {
        // A key no other test uses: the same Apple perl under its versioned name.
        let perl534 = URL(fileURLWithPath: "/usr/bin/perl5.34")
        let passing = #"anchor apple and identifier "com.apple.perl5""#
        let failing = #"anchor apple and identifier "com.apple.perl5.not-this""#
        let before = AdapterCodeCheck.interpreterValidations.withLock { $0 }

        for _ in 1 ... 3 {
            try AdapterCodeCheck.validateInterpreter(perl534, requirement: passing)
        }
        #expect(AdapterCodeCheck.interpreterValidations.withLock { $0 } == before + 1)

        for _ in 1 ... 3 {
            #expect(throws: AdapterCodeCheckError.self) {
                try AdapterCodeCheck.validateInterpreter(perl534, requirement: failing)
            }
        }
        // A failure isn't cached, so each try validates again.
        #expect(AdapterCodeCheck.interpreterValidations.withLock { $0 } == before + 4)
    }

    @Test func theStreamCommandSetsApplesPathFileSwitches() throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "adapter-env-\(UUID().uuidString)/MediaRemoteAdapter.framework")
        let resources = scratch.appending(path: "Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        try Data().write(to: resources.appending(path: "mediaremote-adapter.pl"))

        let built = try #require(AdapterCommand.stream(framework: scratch))

        #expect(AdapterCommand.isCleanEnvironment(built.environment))
        #expect(built.environment["NO_PERL_PREPENDTOPATH"] == "1")
        #expect(built.environment["NO_PERL_APPENDTOPATH"] == "1")
        #expect(Set(built.environment.keys) == ["PATH", "HOME", "TMPDIR", "NO_PERL_PREPENDTOPATH", "NO_PERL_APPENDTOPATH"])
        #expect(built.executable == "/usr/bin/perl")
        #expect(Array(built.arguments.prefix(AdapterCommand.perlPrologue.count)) == AdapterCommand.perlPrologue)
        #expect(!AdapterCommand.perlPrologue[2].contains("'"), "the prologue pastes into a single-quoted shell string")
    }

    @Test func aSignedCheckSummarisesWhatItVouchesFor() {
        let check = AdapterCodeCheck.signed(team: "3SW53F7NYJ", frameworkIdentifier: "com.example.MediaRemoteAdapter")

        #expect(check.summary == "team 3SW53F7NYJ, com.example.MediaRemoteAdapter, interpreter com.apple.perl")
        #expect(!check.isSkipped)
    }

    @Test func aCommandWithoutAFrameworkFails() {
        let check = AdapterCodeCheck.signed(team: "3SW53F7NYJ", frameworkIdentifier: "com.example.MediaRemoteAdapter")

        #expect(throws: AdapterCodeCheckError.self) { try check(command(framework: nil)) }
    }

    @Test(arguments: [
        ("3sw53f7nyj", "com.example.MediaRemoteAdapter"),
        ("3SW53F7NY", "com.example.MediaRemoteAdapter"),
        ("3SW53F7NYJ", #"com.example" or anchor apple or identifier "x"#),
    ])
    func aMalformedTeamOrIdentifierIsRefused(team: String, identifier: String) {
        let check = AdapterCodeCheck.signed(team: team, frameworkIdentifier: identifier)

        #expect(throws: AdapterCodeCheckError(subject: "the requirement", reason: "has a malformed team or identifier")) {
            try check(command(framework: Self.missingFramework))
        }
    }

    @Test func theSkippedCheckPassesAnythingAndSaysSo() throws {
        #expect(AdapterCodeCheck.skipped.isSkipped)
        try AdapterCodeCheck.skipped(command(executable: "/bin/sh", framework: nil))
    }

    // MARK: A signed framework

    /// Any built framework named by REBRAB_ADAPTER_FRAMEWORK, signed or not.
    private static let builtFramework = ProcessInfo.processInfo.environment["REBRAB_ADAPTER_FRAMEWORK"].map(URL.init(fileURLWithPath:))

    /// A built framework signed with a team, as in a signed Debug build.
    private static let signed: (url: URL, team: String, identifier: String)? = {
        guard let path = ProcessInfo.processInfo.environment["REBRAB_ADAPTER_FRAMEWORK"] else { return nil }
        let url = URL(fileURLWithPath: path)
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any],
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              let identifier = info[kSecCodeInfoIdentifier as String] as? String
        else {
            return nil
        }
        return (url, team, identifier)
    }()

    @Test(.enabled(if: signed != nil, "REBRAB_ADAPTER_FRAMEWORK names no framework signed with a team"))
    func theSignedFrameworkPasses() throws {
        let signed = try #require(Self.signed)
        let check = AdapterCodeCheck.signed(team: signed.team, frameworkIdentifier: signed.identifier)

        try check(command(framework: signed.url))
    }

    @Test(.enabled(if: signed != nil, "REBRAB_ADAPTER_FRAMEWORK names no framework signed with a team"))
    func anotherTeamOrIdentifierFails() throws {
        let signed = try #require(Self.signed)

        #expect(throws: AdapterCodeCheckError.self) {
            try AdapterCodeCheck.signed(team: "AAAAAAAAAA", frameworkIdentifier: signed.identifier)(command(framework: signed.url))
        }
        #expect(throws: AdapterCodeCheckError.self) {
            try AdapterCodeCheck.signed(team: signed.team, frameworkIdentifier: "com.example.Other")(command(framework: signed.url))
        }
    }

    @Test(.enabled(if: signed != nil, "REBRAB_ADAPTER_FRAMEWORK names no framework signed with a team"))
    func aTamperedScriptFails() throws {
        let signed = try #require(Self.signed)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "adapter-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let copy = scratch.appending(path: signed.url.lastPathComponent)
        try FileManager.default.copyItem(at: signed.url, to: copy)
        let check = AdapterCodeCheck.signed(team: signed.team, frameworkIdentifier: signed.identifier)
        try check(command(framework: copy))

        let script = copy.appending(path: "Resources/mediaremote-adapter.pl")
        let handle = try FileHandle(forWritingTo: script)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("print STDERR \"tampered\\n\";\n".utf8))
        try handle.close()

        #expect(throws: AdapterCodeCheckError.self) { try check(command(framework: copy)) }
    }
}
