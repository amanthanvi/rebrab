//
//  AgentRecoveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation
@testable import NotchAgents
import NotchModuleTestSupport
import Testing

@Suite("Agent installation recovery")
struct AgentRecoveryTests {
    @MainActor
    @Test(arguments: Agent.allCases)
    func installationFollowsOriginalEnvironmentAcrossLaunches(agent: Agent) throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let recorder = try ContextRecorder(module: "agents")
        defer { recorder.tearDown() }
        let host = AgentsHost(owner: .release, socket: fixture.socket, helper: fixture.helper, support: fixture.support)
        let defaults = recorder.context.defaults
        let environmentFolder = fixture.root.appending(path: "A")
        let defaultFolder = fixture.root.appending(path: "." + agent.rawValue)
        for url in [environmentFolder, defaultFolder] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        let variable = agent == .codex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"
        let first = try host.folder(for: agent, bookmark: nil, environment: [variable: environmentFolder.path], home: fixture.root)
        let installer = try host.installer(for: agent, folder: first, working: false)
        let preview = try installer.preview()
        preview.rememberFolder(in: defaults)
        try installer.commit(preview)
        preview.recordSuccess(in: defaults)
        let relaunched = try host.folder(for: agent, bookmark: defaults.data(forKey: agent.bookmarkKey), environment: [:], home: fixture.root)
        #expect(relaunched.resolvingSymlinksInPath().path == environmentFolder.resolvingSymlinksInPath().path)
        let remover = try host.installer(for: agent, folder: relaunched, working: false)
        let removal = try remover.preview(expectingRemoval: defaults.bool(forKey: agent.installedKey))
        #expect(removal.action == .remove)
        try remover.commit(removal)
        removal.recordSuccess(in: defaults)
        #expect(!defaults.bool(forKey: agent.installedKey))
        #expect(try FileManager.default.contentsOfDirectory(atPath: defaultFolder.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: environmentFolder.path).isEmpty)
    }

    @Test func staleInstalledFlagCannotCreateHooks() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer()
        let cleanup = try installer.preview(expectingRemoval: true)
        #expect(cleanup.action == .cleanup)
        #expect(cleanup.saved == nil)
        try installer.commit(cleanup)
        #expect(!FileManager.default.fileExists(atPath: cleanup.target.path))
        #expect(try installer.preview().action == .install)
    }

    @Test func failedInstallCleansUpOnlyTheNewBackup() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let directory = fixture.root.appending(path: "locked")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let installer = try AgentHookInstaller(spec: fixture.installer().spec, folder: directory, support: fixture.support)
        let target = directory.appending(path: installer.filename)
        let original = Data(#"{"keep":true}"#.utf8)
        try original.write(to: target)
        let preview = try installer.preview()
        #expect(chmod(directory.path, 0o500) == 0)
        defer { chmod(directory.path, 0o700) }
        #expect(throws: HookProblem.write) { try installer.commit(preview) }
        #expect(try Data(contentsOf: target) == original)
        #expect(!FileManager.default.fileExists(atPath: preview.backup.path))
    }

    @Test(arguments: [false, true])
    func interruptedRemovalRequiresExplicitCleanup(pending: Bool) throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer()
        let target = fixture.root.appending(path: installer.filename)
        try Data(#"{"original":"private"}"#.utf8).write(to: target)
        let installation = try installer.preview()
        try installer.commit(installation)
        let changed = Data(#"{"changed":true}"#.utf8)
        try changed.write(to: target)
        if pending {
            try FileManager.default.moveItem(at: installation.backup, to: installation.backup.appendingPathExtension("pending"))
        }
        let cleanup = try installer.preview()
        #expect(cleanup.action == .cleanup)
        #expect(cleanup.groups.isEmpty)
        #expect(FileManager.default.fileExists(atPath: cleanup.backup.path))
        try Data("{}".utf8).write(to: target)
        #expect(throws: HookProblem.changed) { try installer.commit(cleanup) }
        #expect(FileManager.default.fileExists(atPath: cleanup.backup.path))
        try changed.write(to: target)
        try installer.commit(installer.preview(expectingRemoval: true))
        #expect(!FileManager.default.fileExists(atPath: cleanup.backup.path))
        #expect(try Data(contentsOf: target) == changed)
        #expect(try installer.preview().action == .install)
    }
}
