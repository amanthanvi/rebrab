//
//  AgentInstallerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation
@testable import NotchAgents
import Testing

struct AgentSandbox {
    let root = URL.temporaryDirectory.appending(path: String(UUID().uuidString.prefix(20)))
    var helper: URL { root.appending(path: "Rebrab.app/Contents/Helpers/rebrab-agent-hook") }
    var support: URL { root.appending(path: "Support") }
    var socket: AgentSocket { AgentSocket(directory: root.appending(path: "s").path) }

    init() throws {
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    }

    func dispose() {
        try? FileManager.default.removeItem(at: root)
    }

    func installer(_ agent: Agent = .claude) throws -> AgentHookInstaller {
        let host = AgentsHost(owner: .release, socket: socket, helper: helper, support: support)
        return try host.installer(for: agent, folder: root, working: true)
    }
}

@Suite("Agent install and removal")
struct AgentInstallerTests {
    @Test(arguments: Agent.allCases)
    func privateBackupThenRestore(agent: Agent) throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer(agent)
        let target = fixture.root.appending(path: installer.filename)
        let original = Data(#"{ "unrelated" : "hidden" }"#.utf8)
        try original.write(to: target)
        let preview = try installer.preview()
        #expect(!preview.groups.contains("hidden"))
        #expect(!FileManager.default.fileExists(atPath: preview.backup.path))
        try installer.commit(preview)
        #expect(try Data(contentsOf: preview.backup) == original)
        #expect(try FileManager.default.attributesOfItem(atPath: preview.backup.path)[.posixPermissions] as? Int == 0o600)
        #expect(try Data(contentsOf: target) == preview.after)
        let remove = try installer.preview()
        #expect(remove.removing)
        try installer.commit(remove)
        #expect(try Data(contentsOf: target) == original)
        #expect(!FileManager.default.fileExists(atPath: preview.backup.path))
    }

    @Test func refuseStalePreviewAndPreserveSubsequentEdits() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer()
        let first = try installer.preview()
        let config = Data("{}".utf8)
        try config.write(to: first.target)
        #expect(throws: HookProblem.changed) { try installer.commit(first) }
        #expect(try Data(contentsOf: first.target) == config)
        let second = try installer.preview()
        try installer.commit(second)
        let removal = try installer.preview()
        let installed = try String(contentsOf: removal.target, encoding: .utf8)
        let withEdit = String(installed.dropLast()) + #","added":"other"}"#
        try Data(withEdit.utf8).write(to: removal.target)
        #expect(throws: HookProblem.changed) { try installer.commit(removal) }
        try installer.commit(installer.preview())
        #expect(try String(contentsOf: first.target, encoding: .utf8) == #"{"added":"other"}"#)
    }

    @Test func removeOnlyCreatedFile() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer(.codex)
        let preview = try installer.preview()
        try installer.commit(preview)
        try installer.commit(installer.preview())
        #expect(!FileManager.default.fileExists(atPath: preview.target.path))
    }

    @Test func linksAndPipesAreNeverModified() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer()
        let target = fixture.root.appending(path: installer.filename)
        let external = fixture.root.appending(path: "external")
        try Data("{}".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: external)
        #expect(throws: HookProblem.unsafeTarget) { try installer.preview() }
        try FileManager.default.removeItem(at: target)
        try FileManager.default.linkItem(at: external, to: target)
        #expect(throws: HookProblem.unsafeTarget) { try installer.preview() }
        try FileManager.default.removeItem(at: target)
        #expect(mkfifo(target.path, 0o600) == 0)
        #expect(throws: HookProblem.unsafeTarget) { try installer.preview() }
        #expect(try Data(contentsOf: external) == Data("{}".utf8))
    }

    @Test func trustRecordsSurviveInstallRemovalAndReinstall() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer(.codex)
        let target = fixture.root.appending(path: "config.toml")
        let initial = Data("""
        [features]
        hooks = true

        [hooks.state."file:/host user/hooks.json:pre_tool_use:0:0"] # unrelated tool
        trusted_hash = "sha256:original"

        [hooks.state.'file:/hooks.json:stop:1:0']
        enabled = true
        trusted_content_hash = "sha256:other"
        [profiles.example]
        model = "any"
        """.utf8)
        try initial.write(to: target)
        let preview = try installer.preview()
        #expect(!preview.groups.contains("original"))
        try installer.commit(preview)
        #expect(try Data(contentsOf: target) == initial)
        // Model a user who trusted another handler after installation.
        let edited = initial + Data("\n[hooks.state.\"file:/hooks.json:stop:2:0\"]\ntrusted_hash = \"decision\"\n".utf8)
        try edited.write(to: target)
        try installer.commit(installer.preview(expectingRemoval: true))
        #expect(try Data(contentsOf: target) == edited)
        try installer.commit(installer.preview())
        #expect(try Data(contentsOf: target) == edited)
        try installer.commit(installer.preview(expectingRemoval: true))
        #expect(try Data(contentsOf: target) == edited)
    }

    @Test func stateDoesNotAllowOtherHooksOrStaleTrust() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer(.codex)
        let target = fixture.root.appending(path: "config.toml")
        let state = "[hooks.state.\"file:/hooks.json:stop:0:0\"]\ntrusted_hash = \"existing\"\n"
        try Data(state.utf8).write(to: target)
        let original = try installer.preview()
        try Data((state + "# changed\n").utf8).write(to: target)
        #expect(throws: HookProblem.changed) { try installer.commit(original) }
        let unsafe = [
            "enabled = false", "command = 'run'", "trusted_hash = { cmd = 'not a hash' }",
            "[[hooks.Stop]]", "[hooks.state.'id'.hooks]", "[features]\nhooks = false", "hooks = []",
            "[hooks.state.\"id\"] extra", "[[hooks.state.\"id\"]]", "[hooks.state.\"id\"]\nunknown = true"
        ]
        for suffix in unsafe {
            let bytes = Data((state + suffix).utf8)
            try bytes.write(to: target)
            #expect(throws: HookProblem.unsupportedCodex) { try installer.preview() }
            #expect(try Data(contentsOf: target) == bytes)
            #expect(!FileManager.default.fileExists(atPath: original.target.path))
        }
    }

    @Test func neverModifyTomlOrBypassDisabledHooks() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer(.codex)
        let target = fixture.root.appending(path: "config.toml")
        let preview = try installer.preview()
        for text in ["[hooks]", "features.hooks = false", "features = { codex_hooks = false }"] {
            try Data(text.utf8).write(to: target)
            #expect(throws: HookProblem.unsupportedCodex) { try installer.preview() }
            #expect(try String(contentsOf: target, encoding: .utf8) == text)
        }
        try Data("notify = []".utf8).write(to: target)
        #expect(throws: HookProblem.changed) { try installer.commit(preview) }
        let claude = try fixture.installer()
        try Data(#"{"disableAllHooks": true}"#.utf8).write(to: fixture.root.appending(path: claude.filename))
        #expect(throws: HookProblem.disabled) { try claude.preview() }
    }

    @Test func rejectSwappedParentAndLockedTarget() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let folder = fixture.root.appending(path: "agent")
        let moved = fixture.root.appending(path: "old-agent")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let installer = try AgentHookInstaller(spec: fixture.installer().spec, folder: folder, support: fixture.support)
        let preview = try installer.preview()
        try FileManager.default.moveItem(at: folder, to: moved)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(throws: HookProblem.changed) { try installer.commit(preview) }
        #expect(!FileManager.default.fileExists(atPath: preview.target.path))
        try Data("{}".utf8).write(to: preview.target)
        #expect(chmod(preview.target.path, 0o400) == 0)
        #expect(throws: HookProblem.unsafeTarget) { try installer.preview() }
    }

    @Test func movingAConfigurationFolderStillCleansUpItsBackup() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let folder = fixture.root.appending(path: "agent")
        let moved = fixture.root.appending(path: "moved")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let installer = try AgentHookInstaller(spec: fixture.installer().spec, folder: folder, support: fixture.support)
        let target = folder.appending(path: installer.filename)
        try Data("{}".utf8).write(to: target)
        let preview = try installer.preview()
        try installer.commit(preview)
        try FileManager.default.moveItem(at: folder, to: moved)
        let changed = AgentHookInstaller(spec: installer.spec, folder: moved, support: fixture.support)
        let remove = try changed.preview()
        #expect(remove.backup == preview.backup)
        try changed.commit(remove)
        #expect(try Data(contentsOf: remove.target) == Data("{}".utf8))
        #expect(!FileManager.default.fileExists(atPath: remove.backup.path))
    }

    @Test func codexLeavesActiveFeatureFlagsAndNotifierAlone() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer(.codex)
        let target = fixture.root.appending(path: "config.toml")
        let bytes = Data("notify = []\n[features]\nhooks = true # enabled".utf8)
        try bytes.write(to: target)
        let preview = try installer.preview()
        try installer.commit(preview)
        #expect(try Data(contentsOf: target) == bytes)
        try installer.commit(installer.preview())
        #expect(try Data(contentsOf: target) == bytes)
    }

    @Test func refuseShellCharactersAndCrossOwnerChanges() throws {
        let helper = "/Applications/Some App.app/Contents/Helpers/rebrab-agent-hook"
        let spec = HookSpec(owner: .release, agent: .codex, helper: helper, working: true)
        #expect(throws: HookProblem.unsafePath) { try HookEditor.add(spec, to: nil) }
        let claude = HookSpec(owner: .release, agent: .claude, helper: helper, working: false)
        #expect(try HookEditor.add(claude, to: nil).count > 0)
        let invalid = helper.replacingOccurrences(of: "Some App", with: "Some;App")
        let illegal = HookSpec(owner: .development, agent: .claude, helper: invalid, working: false)
        #expect(throws: HookProblem.unsafePath) { try HookEditor.add(illegal, to: nil) }
    }
}
