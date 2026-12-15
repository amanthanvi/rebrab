//
//  ModuleHostAddressTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Security
import Testing
@testable import ThawModuleKit

/// A module sends only to a Rebrab it can vouch for: the app it ships in, signed by its own team.
@Suite("Module host address")
struct ModuleHostAddressTests {
    private let host = "com.example.rebrab.dev"
    private let team = "TEAM123456"
    private let installed = URL(fileURLWithPath: "/Applications/Rebrab Dev.app")
    private let candidate = URL(fileURLWithPath: "/tmp/candidate/Rebrab.app")
    private var bundledModule: URL { candidate.appending(path: "Contents/Library/Modules/Triggers.app") }
    private var running: [ModuleHostAddress.RunningApp] {
        [
            .init(processIdentifier: 100, bundleIdentifier: host, bundleURL: installed),
            .init(processIdentifier: 200, bundleIdentifier: host, bundleURL: candidate),
            .init(processIdentifier: 300, bundleIdentifier: "com.example.other", bundleURL: URL(fileURLWithPath: "/Applications/Other.app")),
        ]
    }

    private func address(
        pid: Int32?, module: URL?, running: [ModuleHostAddress.RunningApp]? = nil, own: AnchoredTeam.OwnSigning = .team("TEAM123456"), teams: [URL: String] = [:]
    ) -> URL? {
        let signed = teams.isEmpty ? [installed: team, candidate: team] : teams
        return ModuleHostAddress.hostApplicationURL(
            hostBundleIdentifier: host, hostProcessIdentifier: pid, moduleBundleURL: module, own: own, running: running ?? self.running,
            hostTeam: { app in app.bundleURL.flatMap { url in signed.first { ModuleHostAddress.samePlace($0.key, url) }?.value } }
        )
    }

    @Test("A bundled module talks to its enclosing app, whatever process launched it")
    func enclosingAppWins() {
        #expect(address(pid: 100, module: bundledModule) == candidate)
        #expect(address(pid: nil, module: bundledModule) == candidate)
    }

    @Test("A bundled module never falls back to another copy when its own app isn't running")
    func noFallbackForBundledModule() {
        let onlyInstalled = [ModuleHostAddress.RunningApp(processIdentifier: 100, bundleIdentifier: host, bundleURL: installed)]
        #expect(address(pid: 100, module: bundledModule, running: onlyInstalled) == nil)
    }

    @Test("A host that only claims the bundle ID, unsigned or signed by another team, is refused")
    func spoofedHostRefused() {
        #expect(address(pid: 200, module: bundledModule, teams: [installed: team, candidate: "OTHER12345"]) == nil)
        #expect(address(pid: 200, module: nil, teams: [installed: "OTHER12345", candidate: "OTHER12345"]) == nil)
        #expect(address(pid: 200, module: nil, teams: [installed: team, candidate: "OTHER12345"]) == installed)
    }

    @Test("A standalone module talks to the launching copy, else the first trusted one")
    func standaloneModule() {
        #expect(address(pid: 200, module: URL(fileURLWithPath: "/tmp/elsewhere/Triggers.app")) == candidate)
        #expect(address(pid: 999, module: nil) == installed)
        #expect(address(pid: 200, module: nil, running: []) == nil)
    }

    @Test("Only a module whose running code has no team, an ad-hoc test build, trusts its enclosing app unchecked")
    func teamlessModule() {
        #expect(address(pid: nil, module: bundledModule, own: .noTeam, teams: [installed: team, candidate: "OTHER12345"]) == candidate)
        #expect(address(pid: 200, module: nil, own: .noTeam) == nil)
    }

    @Test("A module whose own running code doesn't check out trusts no host, its enclosing app included")
    func unverifiedModuleTrustsNothing() {
        #expect(address(pid: nil, module: bundledModule, own: .unverified) == nil)
        #expect(address(pid: 200, module: nil, own: .unverified) == nil)
    }

    @Test("At the enclosing app's place, a second process there is tried when the first is refused")
    func enclosingPlaceTriesEachProcess() {
        let twice = [
            ModuleHostAddress.RunningApp(processIdentifier: 200, bundleIdentifier: host, bundleURL: candidate),
            ModuleHostAddress.RunningApp(processIdentifier: 201, bundleIdentifier: host, bundleURL: candidate),
        ]
        let url = ModuleHostAddress.hostApplicationURL(
            hostBundleIdentifier: host, hostProcessIdentifier: nil, moduleBundleURL: bundledModule, own: .team(team), running: twice,
            hostTeam: { $0.processIdentifier == 201 ? team : nil }
        )
        #expect(url == candidate)
    }

    @Test("A module's own signature: nothing unless its running code checks out, and no team only when none is named")
    func ownSigning() {
        let teamless: [String: Any] = [kSecCodeInfoIdentifier as String: "com.example.module"]
        let signed: [String: Any] = [kSecCodeInfoTeamIdentifier as String: "TEAM123456"]
        // A file swapped in on disk after launch: the running code no longer checks out, whatever the file says.
        #expect(AnchoredTeam.ownSigning(isValid: false, info: teamless, isAnchored: { _ in true }) == .unverified)
        #expect(AnchoredTeam.ownSigning(isValid: false, info: signed, isAnchored: { _ in true }) == .unverified)
        #expect(AnchoredTeam.ownSigning(isValid: true, info: nil, isAnchored: { _ in true }) == .unverified)
        #expect(AnchoredTeam.ownSigning(isValid: true, info: teamless, isAnchored: { _ in false }) == .noTeam)
        #expect(AnchoredTeam.ownSigning(isValid: true, info: signed, isAnchored: { _ in true }) == .team("TEAM123456"))
        #expect(AnchoredTeam.ownSigning(isValid: true, info: signed, isAnchored: { _ in false }) == .unverified)
    }

    @Test("Only the hosts the answer depends on are checked, the launcher first")
    func checksOnlyWhatItNeeds() {
        var checked: [Int32] = []
        let url = ModuleHostAddress.hostApplicationURL(
            hostBundleIdentifier: host, hostProcessIdentifier: 200, moduleBundleURL: nil, own: .team(team), running: running,
            hostTeam: { app in checked.append(app.processIdentifier); return team }
        )
        #expect(url == candidate)
        #expect(checked == [200])
        checked = []
        _ = ModuleHostAddress.hostApplicationURL(
            hostBundleIdentifier: host, hostProcessIdentifier: nil, moduleBundleURL: bundledModule, own: .noTeam, running: running,
            hostTeam: { app in checked.append(app.processIdentifier); return nil }
        )
        #expect(checked.isEmpty)
    }

    @Test("Paths match through symbolic links, and only the Modules folder of an app counts as enclosing")
    func symlinks() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ModuleHostAddressTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let real = base.appending(path: "Real.app/Contents/Library/Modules/Triggers.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let link = base.appending(path: "Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base.appending(path: "Real.app"))
        let viaLink = link.appending(path: "Contents/Library/Modules/Triggers.app")
        let enclosing = try #require(ModuleHostAddress.enclosingAppURL(ofModuleAt: viaLink))
        #expect(ModuleHostAddress.samePlace(enclosing, base.appending(path: "Real.app")))
        #expect(ModuleHostAddress.enclosingAppURL(ofModuleAt: base.appending(path: "Triggers.app")) == nil)
    }

    @Test("A host that checks out is kept for that process only, and a refusal is never kept")
    func hostTrustCache() {
        var trust = HostTrust()
        var checks = 0
        var answer = AnchoredTeam.Check.refused("not yet")
        var reasons: [String] = []
        let team = { (pid: Int32, start: UInt64?) in
            trust.team(
                of: .init(processIdentifier: pid, bundleIdentifier: "com.example.rebrab.dev", bundleURL: nil), startTime: start,
                check: { _ in checks += 1; return answer }, refused: { reasons.append($0) }
            )
        }
        #expect(team(200, 1) == nil)
        #expect(team(200, 1) == nil)
        #expect(checks == 2)
        #expect(reasons == ["not yet", "not yet"])
        answer = .anchored(team: "TEAM123456")
        #expect(team(200, 1) == "TEAM123456")
        #expect(team(200, 1) == "TEAM123456")
        #expect(checks == 3)
        // The same PID reused by a process that started later is checked again, and refused.
        answer = .refused("other team")
        #expect(team(200, 2) == nil)
        #expect(checks == 4)
        // With no start time to bind it to, nothing is kept.
        answer = .anchored(team: "TEAM123456")
        #expect(team(300, nil) == "TEAM123456")
        #expect(team(300, nil) == "TEAM123456")
        #expect(checks == 6)
    }

    /// What a link did against a fake system, behind a lock, since the link works on its own queue.
    private final class LinkLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _opened: [String] = []
        private var _checks = 0
        private var _team = "OTHER12345"

        var opened: [String] { lock.withLock { _opened } }
        var checks: Int { lock.withLock { _checks } }
        func open(_ url: URL) { lock.withLock { _opened.append(url.host ?? "") } }
        func check() -> AnchoredTeam.Check {
            lock.withLock {
                _checks += 1
                return _team == "TEAM123456" ? .anchored(team: _team) : .refused("signed by \(_team)")
            }
        }

        func sign(_ team: String) { lock.withLock { _team = team } }
    }

    @Test("The link sends in the order asked, only to a host that checks out, and checks a refused host again")
    func linkSendsInOrder() {
        let log = LinkLog()
        let candidate = candidate
        let link = ModuleHostLink(
            hostBundleIdentifier: host, hostProcessIdentifier: 200, moduleBundleURL: bundledModule,
            environment: .init(
                running: { [host] _ in [.init(processIdentifier: 200, bundleIdentifier: host, bundleURL: candidate)] },
                startTime: { _ in 1 },
                check: { _ in log.check() },
                ownSigning: { .team("TEAM123456") },
                open: { url, _ in log.open(url) }
            )
        )
        link.send(URL(string: "rebrab://one")!)
        #expect(!link.isHostRunning())
        #expect(log.opened.isEmpty)
        #expect(log.checks == 2, "A refusal isn't kept")
        log.sign("TEAM123456")
        for name in ["two", "three", "four"] {
            link.send(URL(string: "rebrab://\(name)")!)
        }
        link.waitForPendingSends()
        #expect(log.opened == ["two", "three", "four"])
        #expect(log.checks == 3, "A host that checked out is kept for that process")
        #expect(link.isHostRunning())
    }

    /// The module's own signature as a fake system reads it, behind a lock.
    private final class OwnSigningLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _reads = 0
        private var _signing = AnchoredTeam.OwnSigning.unverified

        var reads: Int { lock.withLock { _reads } }
        func read() -> AnchoredTeam.OwnSigning { lock.withLock { _reads += 1; return _signing } }
        func set(_ signing: AnchoredTeam.OwnSigning) { lock.withLock { _signing = signing } }
    }

    @Test("The link reads its own signature again after one that doesn't check out, and keeps one that does")
    func linkRereadsUnverifiedOwnSigning() {
        let log = LinkLog()
        let own = OwnSigningLog()
        let candidate = candidate
        log.sign("TEAM123456")
        let link = ModuleHostLink(
            hostBundleIdentifier: host, hostProcessIdentifier: 200, moduleBundleURL: bundledModule,
            environment: .init(
                running: { [host] _ in [.init(processIdentifier: 200, bundleIdentifier: host, bundleURL: candidate)] },
                startTime: { _ in 1 },
                check: { _ in log.check() },
                ownSigning: { own.read() },
                open: { url, _ in log.open(url) }
            )
        )
        link.send(URL(string: "rebrab://one")!)
        #expect(!link.isHostRunning())
        #expect(own.reads == 2, "An unverified signature is read again at the next send")
        #expect(log.opened.isEmpty)
        #expect(log.checks == 0, "A module that can't vouch for itself checks no host")
        own.set(.team("TEAM123456"))
        link.send(URL(string: "rebrab://two")!)
        link.waitForPendingSends()
        // Read now, the signature wouldn't check out, as after a file is swapped in on disk; what was read before is kept.
        own.set(.unverified)
        link.send(URL(string: "rebrab://three")!)
        link.waitForPendingSends()
        #expect(log.opened == ["two", "three"])
        #expect(own.reads == 3, "A signature that checked out is read once")
        #expect(link.isHostRunning())
        #expect(own.reads == 3)
    }

    @Test("A process's start time reads for this process and not for one that doesn't exist")
    func startTime() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let start = ModuleHostLink.Environment.processStartTime(pid)
        #expect(start != nil)
        #expect(ModuleHostLink.Environment.processStartTime(pid) == start)
        #expect(ModuleHostLink.Environment.processStartTime(Int32.max) == nil)
    }

    @Test("The anchored requirement takes only a team ID, so a signer's text can't change its meaning")
    func requirementText() {
        #expect(AnchoredTeam.requirementText("TEAM123456") == #"anchor apple generic and certificate leaf[subject.OU] = "TEAM123456""#)
        #expect(AnchoredTeam.requirementText(#"TEAM" or true"#) == nil)
        #expect(AnchoredTeam.requirementText("team123456") == nil)
        #expect(AnchoredTeam.requirement("TEAM123456") != nil)
    }

    @Test("A process that isn't running is refused, with a reason")
    func missingProcessRefused() {
        guard case let .refused(reason) = AnchoredTeam.ofProcess(Int32.max) else {
            Issue.record("A missing process checked out")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test("The launcher's process ID reads from the environment, and nothing else does")
    func environment() {
        #expect(ModuleHostAddress.hostProcessIdentifier(environment: ["THAW_HOST_PID": "4242"]) == 4242)
        #expect(ModuleHostAddress.hostProcessIdentifier(environment: ["THAW_HOST_PID": "x"]) == nil)
        #expect(ModuleHostAddress.hostProcessIdentifier(environment: ["THAW_HOST_PID": "0"]) == nil)
        #expect(ModuleHostAddress.hostProcessIdentifier(environment: [:]) == nil)
    }
}
