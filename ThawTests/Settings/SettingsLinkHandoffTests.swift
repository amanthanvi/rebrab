//
//  SettingsLinkHandoffTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Testing
@testable import Thaw

/// #428 PR 3b: the host's handoff directory for each link generation, and the settings process's view of it. Scratch roots
/// only, never the real temporary folder.
@MainActor
@Suite("Settings link handoff, per generation", .serialized, .windowsOffDesktop)
struct SettingsLinkHandoffTests {
    private let scratch: HandoffScratch

    init() throws {
        scratch = try HandoffScratch()
    }

    private func tokens(_ list: [UUID]) -> () -> UUID {
        var left = list
        return { left.removeFirst() }
    }

    @Test("Without a root nothing is made and the child is launched without a token")
    func noRootMakesNothing() {
        let handoffs = SettingsLinkHandoffs(root: nil)
        #expect(handoffs.create(generation: 1).isEmpty)
        #expect(handoffs.directory(generation: 1) == nil)
    }

    @Test("A generation's directory is named to the child by the token that won, after an existing name too")
    func createNamesTheWinningToken() throws {
        let first = UUID(), second = UUID()
        let handoffs = SettingsLinkHandoffs(root: scratch.root, makeToken: tokens([first, first, second]))
        #expect(handoffs.create(generation: 1) == ["--link-token", first.uuidString])
        #expect(handoffs.create(generation: 2) == ["--link-token", second.uuidString], "the clash is retried, and the new token named")
        let made = try #require(handoffs.directory(generation: 2))
        #expect(made.token == second && scratch.exists(scratch.leaf(made.leafName)))
        #expect(handoffs.directory(generation: 1)?.token == first)
    }

    @Test("A directory that can't be made leaves the child without a token")
    func failedCreateLeavesNoToken() {
        mkdir(scratch.parent.path, 0o755)
        let handoffs = SettingsLinkHandoffs(root: scratch.root)
        #expect(handoffs.create(generation: 1).isEmpty)
        #expect(handoffs.directory(generation: 1) == nil)
        #expect(HandoffDirectory.Failure.parent(EPERM).logToken == "parent(1)", "the log names the check and its errno")
    }

    @Test("Release removes a generation's directory once and leaves the others")
    func releaseIsPerGenerationAndOnce() throws {
        let handoffs = SettingsLinkHandoffs(root: scratch.root)
        _ = handoffs.create(generation: 1)
        _ = handoffs.create(generation: 2)
        let one = try scratch.leaf(#require(handoffs.directory(generation: 1)).leafName)
        let two = try scratch.leaf(#require(handoffs.directory(generation: 2)).leafName)
        handoffs.release(generation: 1)
        #expect(!scratch.exists(one) && handoffs.directory(generation: 1) == nil)
        #expect(scratch.exists(two) && handoffs.directory(generation: 2) != nil)
        handoffs.release(generation: 1)
        #expect(scratch.exists(two), "a second release does nothing")
    }

    @Test("The child opens the directory its token names, from the parsed UUID, and nothing else")
    func childOpensWhatItsTokenNames() throws {
        let handoffs = SettingsLinkHandoffs(root: scratch.root)
        let arguments = ["--settings", "Profiles", "--link-version", String(SettingsLinkVersion.current)] + handoffs.create(generation: 1)
        let host = try #require(handoffs.directory(generation: 1))
        let opened = try #require(SettingsLinkHandoffs.childDirectory(arguments: arguments, hostPID: getpid(), root: scratch.root))
        #expect(opened.identity == host.identity && !opened.ownsDirectory)

        let lowercased = ["--link-token", host.token.uuidString.lowercased()]
        #expect(SettingsLinkHandoffs.childDirectory(arguments: lowercased, hostPID: getpid(), root: scratch.root)?.identity == host.identity)
        let refused = [[], ["--link-token"], ["--link-token", "../\(host.leafName)"], ["--link-token", "x"], ["--link-token", UUID().uuidString]]
        for arguments in refused {
            #expect(SettingsLinkHandoffs.childDirectory(arguments: arguments, hostPID: getpid(), root: scratch.root) == nil, "\(arguments)")
        }
        #expect(SettingsLinkHandoffs.childDirectory(arguments: arguments, hostPID: getpid() + 1, root: scratch.root) == nil, "another host's")
        let elsewhere = try HandoffScratch()
        #expect(SettingsLinkHandoffs.childDirectory(arguments: arguments, hostPID: getpid(), root: elsewhere.root) == nil)
        #expect(!elsewhere.exists(elsewhere.parent), "the child makes nothing")
    }

    // MARK: The host

    private var leaves: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: scratch.parent.path)) ?? []
    }

    private func host(_ child: FakeSettingsChild, tokens list: [UUID] = [UUID(), UUID()], testing: [String] = []) -> SettingsProcessHost {
        SettingsProcessHost(
            app: SettingsProcessHost.AppSide(
                reloadSettings: {}, openInApp: { _ in }, pageChanged: { _ in }, quit: {},
            ),
            isEnabled: { true },
            launch: { try child.launch(arguments: $0, onEnd: $1) },
            childArguments: testing,
            handoffRoot: scratch.root,
            tokenGenerator: tokens(list)
        )
    }

    @Test("The host names the generation's directory after the version and before the testing arguments, by the token that won")
    func hostNamesTheDirectory() throws {
        let first = UUID(), second = UUID()
        mkdir(scratch.parent.path, 0o700)
        mkdir(scratch.leaf("\(getpid())-\(first.uuidString)").path, 0o700)
        let child = FakeSettingsChild()
        let testing = [TestingLaunchOptions.noItemCaptureArgument, "YES"]
        let host = host(child, tokens: [first, second], testing: testing)
        #expect(host.show(pane: "About", simpleMode: false))
        let arguments = try #require(child.launches.first).arguments
        #expect(arguments == ["--settings", "About", "--link-version", String(SettingsLinkVersion.current), "--link-token", second.uuidString] + testing)
        #expect(host.currentImportHandoff?.token == second)
    }

    @Test("A launch that fails removes the directory made for it")
    func failedLaunchRemovesTheDirectory() {
        let child = FakeSettingsChild()
        child.failsToLaunch = true
        let host = host(child)
        #expect(!host.show(pane: "About", simpleMode: false))
        #expect(leaves.isEmpty && host.handoffs.directory(generation: 1) == nil)
    }

    @Test("The settings process closing its end removes its directory")
    func endOfLinkRemovesTheDirectory() async throws {
        let child = FakeSettingsChild()
        let host = host(child)
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(leaves.count == 1)
        try #require(child.launches.first).fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait(timeout: .seconds(5)) { leaves.isEmpty })
        #expect(host.currentImportHandoff == nil)
    }

    @Test("Retiring a process removes its directory at once, before its link ends, and the next one gets its own")
    func retireRemovesTheDirectoryAtOnce() async throws {
        let child = FakeSettingsChild()
        let host = host(child)
        #expect(host.show(pane: "About", simpleMode: false))
        let first = try #require(host.currentImportHandoff).leafName
        child.isRunning = false
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(!leaves.contains(first) && host.handoffs.directory(generation: 1) == nil, "gone as the retire begins")
        #expect(await settingsLinkWait(timeout: .seconds(5)) { child.launches.count == 2 })
        #expect(leaves.count == 1 && host.currentImportHandoff?.leafName != first)
        try child.launches[0].fromChild.fileHandleForWriting.close()
    }

    @Test("The app's own host makes its directories in the per-user temporary folder")
    func appStateHostUsesTheRealRoot() throws {
        let root = try #require(SettingsLinkHandoffs.defaultRoot)
        #expect(AppState().settingsProcessHost.handoffs.root == root)
    }

    @Test("The app's Profiles link imports from the directory of the generation now linked")
    func appLinkReadsTheCurrentGeneration() async throws {
        struct Carrier: Codable { let file: UUID }  // ProfilesLink's file-private ImportHandoff, field for field
        let child = FakeSettingsChild()
        let host = host(child)
        let profiles = try ProfileTestDirectory.make(seeding: ["Work"])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let appState = ProfileManager.$directoryOverride.withValue(profiles) {
            AppState.$settingsProcessHostForTesting.withValue(host) {
                let appState = AppState()
                _ = appState.settingsProcessHost
                return appState
            }
        }
        #expect(host.show(pane: "Profiles", simpleMode: false))
        let directory = try #require(host.currentImportHandoff)
        let handler = try #require(ProfilesLink.app(appState).requests[ProfilesLink.importHandoff])
        let contents = try #require(appState.profileManager.exportAllProfiles().json)
        let file = UUID()
        let payload = try #require(SettingsLinkPayload.encode(Carrier(file: file)))
        _ = try await LayoutBackups.$asked.withValue(LayoutBackups.BackupRequests()) {
            try await directory.withHandoffFile(file, writing: Data(contents.utf8)) { try await handler(payload) }
        }
        #expect(appState.profileManager.profiles.map(\.name) == ["Work", "Work"])
        try child.launches[0].fromChild.fileHandleForWriting.close()
    }
}
