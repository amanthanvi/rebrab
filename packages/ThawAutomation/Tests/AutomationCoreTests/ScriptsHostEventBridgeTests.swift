//
//  ScriptsHostEventBridgeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AutomationCore
import Foundation
import Testing
@testable import ThawAutomation
import ThawModuleKit

@MainActor
@Suite("Scripts host event bridge")
struct ScriptsHostEventBridgeTests {
    @Test("M8: AutomationAppDelegate ignores removed public profile-switch distributed notifications behaviourally")
    func removedPublicNotificationsInvokeZeroHooksOnScriptsBridge() async throws {
        // 1. Source check: AutomationAppDelegate installs zero DistributedNotificationCenter observers.
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let delegateSource = try String(
            contentsOf: packageRoot.appending(path: "Sources/ThawAutomation/AutomationAppDelegate.swift"),
            encoding: .utf8
        )
        #expect(!delegateSource.contains("DistributedNotificationCenter"))
        #expect(!delegateSource.contains("module.profile.willApply"))
        #expect(!delegateSource.contains("module.profile.didApply"))
        #expect(!delegateSource.contains("listeningQuery"))

        // 2. Behavioural check on the real AutomationAppDelegate wiring with an isolated random-UUID host ID.
        let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let randomHost = "com.example.test.\(UUID().uuidString)"
        let profileID = UUID()
        var ranHooks: [String] = []
        let config = HookConfiguration(
            globalPreHook: HookScript(path: "/global-pre"),
            globalPostHook: HookScript(path: "/global-post")
        )
        let runner = ProfileSwitchRunner(configuration: { config }) { hook, _ in
            if let hook { ranHooks.append(hook.path) }
        }
        let delegate = AutomationAppDelegate()
        let bridge = delegate.startHostEventChannel(
            runner: runner,
            hostBundleIdentifier: randomHost,
            clientConfiguration: ModuleEventClient.Configuration(
                role: .scripts,
                hostBundleIdentifier: randomHost,
                hostProcessIdentifier: nil,
                socketPathHint: nil,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                watchRunningApps: false,
                runningHosts: { [] }
            )
        )
        defer { delegate.tearDownForTesting() }

        let center = DistributedNotificationCenter.default()
        for suffix in ["willApply", "didApply", "active", "listening", "listeningQuery"] {
            center.postNotificationName(
                Notification.Name("\(randomHost).module.profile.\(suffix)"),
                object: nil,
                userInfo: ["profileID": profileID.uuidString, "profileName": "Forged"],
                deliverImmediately: true
            )
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(ranHooks.isEmpty, "Real AutomationAppDelegate wiring must ignore removed public distributed notifications")

        // 3. Authenticated socket events through the delegate's bridge still run hooks cleanly.
        let incarnation = HostIncarnation(pid: 42, startTime: 100, pidVersion: 1)
        let sw = ProfileSwitch(profileID: profileID, profileName: "Work", previousProfileID: nil, previousProfileName: nil)
        await bridge.handle(.profileSwitch(sequence: 1, switchID: sw.switchID, phase: .willApply, event: sw), from: incarnation)?.value
        await bridge.handle(.profileSwitch(sequence: 2, switchID: sw.switchID, phase: .didApply, event: sw), from: incarnation)?.value
        #expect(ranHooks == ["/global-pre", "/global-post"])
    }

    @Test("Authenticated hostQuitting stops hook delivery until a new host incarnation connects")
    func hostQuittingResetsAcrossIncarnations() async {
        let profileID = UUID()
        var ranHooks: [String] = []
        var quitCount = 0
        let runner = ProfileSwitchRunner(configuration: { HookConfiguration(globalPreHook: HookScript(path: "/pre")) }) { hook, _ in
            if let hook { ranHooks.append(hook.path) }
        }
        let bridge = ScriptsHostEventBridge(runner: runner, onHostQuitting: { quitCount += 1 })

        let host1 = HostIncarnation(pid: 100, startTime: 1000, pidVersion: 1)
        let host2 = HostIncarnation(pid: 200, startTime: 2000, pidVersion: 1)

        _ = bridge.handle(.hostQuitting(sequence: 1), from: host1)
        #expect(bridge.isHostQuitting)
        #expect(quitCount == 1)

        let ignored = ProfileSwitch(profileID: profileID, profileName: "Ignored", previousProfileID: nil, previousProfileName: nil)
        #expect(bridge.handle(.profileSwitch(sequence: 2, switchID: ignored.switchID, phase: .willApply, event: ignored), from: host1) == nil)
        #expect(ranHooks.isEmpty)

        // New host incarnation resets quit state for adopted/hand-launched modules.
        bridge.handleConnected(incarnation: host2)
        #expect(!bridge.isHostQuitting)
        let fresh = ProfileSwitch(profileID: profileID, profileName: "Fresh", previousProfileID: nil, previousProfileName: nil)
        await bridge.handle(.profileSwitch(sequence: 1, switchID: fresh.switchID, phase: .willApply, event: fresh), from: host2)?.value
        #expect(ranHooks == ["/pre"])
    }

    @Test("Sol B4 & Opus N-1: unpaced burst of matched pairs over socket runs every accepted post-hook in order via DispatchQueue.main")
    func burstOfPairedEventsOverSocketRunsEveryPostHookInOrder() async throws {
        let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"

        var serverReady = false
        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .scripts, identity: peer, startTime: nil))
                }
            ),
            onPeerReady: { role, _, _ in
                if role == .scripts { serverReady = true }
            }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        var recordedPres: [String] = []
        var recordedPosts: [String] = []
        var sawUnstructuredTaskInCallback = false
        let config = HookConfiguration(
            globalPreHook: HookScript(path: "/global-pre"),
            globalPostHook: HookScript(path: "/global-post")
        )
        let runner = ProfileSwitchRunner(configuration: { config }) { _, context in
            if context.phase == .pre {
                recordedPres.append(context.profileName)
            } else if context.phase == .post {
                recordedPosts.append(context.profileName)
            }
        }
        let bridge = ScriptsHostEventBridge(
            runner: runner,
            onWillApply: {
                if withUnsafeCurrentTask(body: { $0 != nil }) {
                    sawUnstructuredTaskInCallback = true
                }
            }
        )
        bridge.start(configuration: ModuleEventClient.Configuration(
            role: .scripts,
            hostBundleIdentifier: hostID,
            hostProcessIdentifier: getpid(),
            socketPathHint: path,
            moduleBundleURL: nil,
            applicationSupport: root,
            temporaryDirectory: root,
            watchRunningApps: false,
            authenticator: { tokenData in
                guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
            }
        ))
        defer { bridge.stop() }

        for _ in 0 ..< 100 where !serverReady {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(serverReady)

        // Send all 12 matched (willApply, didApply) pairs back-to-back WITHOUT waiting between pairs!
        let pairCount = 12
        for idx in 0 ..< pairCount {
            let sw = ProfileSwitch(profileID: UUID(), profileName: "P\(idx)", previousProfileID: nil, previousProfileName: nil)
            server.send(to: .scripts) { seq in .profileSwitch(sequence: seq, switchID: sw.switchID, phase: .willApply, event: sw) }
            server.send(to: .scripts) { seq in .profileSwitch(sequence: seq, switchID: sw.switchID, phase: .didApply, event: sw) }
        }

        for _ in 0 ..< 200 where recordedPosts.count < pairCount {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(!sawUnstructuredTaskInCallback, "Client callbacks must run on serial DispatchQueue.main, not unstructured Tasks")
        let expectedNames = (0 ..< pairCount).map { "P\($0)" }
        #expect(recordedPres == expectedNames, "Every accepted pre-hook in an unpaced burst must run in strict order")
        #expect(recordedPosts == expectedNames, "Every accepted post-hook in an unpaced burst must run in strict order")
    }
}
