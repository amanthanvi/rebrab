//
//  HookEditingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation
@testable import NotchAgents
import Testing

@Suite("Hook configuration")
struct HookEditingTests {
    private let helper = "/Applications/Rebrab.app/Contents/Helpers/rebrab-agent-hook"

    @Test(arguments: [
        "{}",
        "{ \n  \"hooks\"  : {  }   }",
        #"{ "hooks" : {"Stop": [ ]}, "env":{"secret":"keep"} }"#,
        #"{ "hooks": {"Stop": [ {"hooks":[{"type":"command","command":"other"}]} ]},"number":1.2300e-4 }"#,
    ])
    func installAndRemovePreserveEverythingElse(original: String) throws {
        let before = Data(original.utf8)
        let spec = HookSpec(owner: .release, agent: .claude, helper: helper, working: false)
        let added = try HookEditor.add(spec, to: before)
        #expect(try HookEditor.owned(in: added, agent: .claude, owner: .release) == spec)
        #expect(throws: HookProblem.alreadyInstalled) { try HookEditor.add(spec, to: added) }
        #expect(try HookEditor.remove(spec, from: added, original: before) == before)
    }

    @Test func noShellForClaudeAndAsyncOnlyForCodex() throws {
        let claude = HookSpec(owner: .release, agent: .claude, helper: helper, working: false)
        let codex = HookSpec(owner: .development, agent: .codex, helper: helper, working: false)
        #expect(claude.group(.permission).hooks.first?.args?.first == "emit")
        #expect(claude.group(.permission).hooks.first?.command == helper)
        #expect(codex.events == [.permission, .stop, .interrupt])
        #expect(codex.group(.permission).hooks.first?.async == true)
        #expect(codex.group(.permission).hooks.first?.timeout == 5)
        #expect(codex.group(.stop).hooks.first?.async == true)
        #expect(codex.group(.stop).hooks.first?.timeout == 5)
        #expect(codex.group(.interrupt).hooks.first?.timeout == 3)
        #expect(codex.group(.stop).hooks.first?.command == helper + " emit --rebrab-agent-hook-v1 --owner com.amanthanvi.rebrab.dev --agent codex --event Stop")
        let installed = try HookEditor.add(codex, to: nil)
        #expect(try HookEditor.remove(codex, from: installed, original: nil) == nil)
    }

    @Test(arguments: ["", "[]", "invalid", #"{"hooks":[]}"#, #"{"hooks":{"Stop":{}}}"#, #"{"hooks":{}, "ho\u006fks":{}}"#, #"{"hooks":{},}"#])
    func refuseMalformedJSON(original: String) {
        let spec = HookSpec(owner: .release, agent: .codex, helper: helper, working: true)
        #expect(throws: HookProblem.invalidJSON) { try HookEditor.add(spec, to: Data(original.utf8)) }
    }

    @Test func codexPermissionsAreAlwaysAsyncAndOlderInstallationsRemainRemovable() throws {
        for working in [true, false] {
            let spec = HookSpec(owner: .release, agent: .codex, helper: helper, working: working)
            let bytes = try HookEditor.add(spec, to: nil)
            let text = String(decoding: bytes, as: UTF8.self)
            #expect(text.contains("PermissionRequest"))
            #expect(!text.contains("onFailure"))
            #expect(!text.contains("SessionEnd"))
            #expect(!text.contains("UserPromptSubmit"))
            let changed = text.replacingOccurrences(of: #""async":true"#, with: #""async":false"#)
            #expect(throws: HookProblem.modified) { try HookEditor.owned(in: Data(changed.utf8), agent: .codex, owner: .release) }
            var old = spec
            old.includesPermission = false
            let previous = try HookEditor.add(old, to: nil)
            let recognized = try #require(try HookEditor.owned(in: previous, agent: .codex, owner: .release))
            #expect(!recognized.events.contains(.permission))
            #expect(try HookEditor.remove(recognized, from: previous, original: nil) == nil)
        }
    }

    @Test func avoidOtherBuildsAndRefuseModifiedEntries() throws {
        let first = HookSpec(owner: .development, agent: .codex, helper: helper, working: false)
        let second = HookSpec(owner: .release, agent: .codex, helper: helper, working: true)
        let foreign = try HookEditor.add(first, to: nil)
        let both = try HookEditor.add(second, to: foreign)
        #expect(try HookEditor.remove(second, from: both, original: foreign) == foreign)
        let changed = String(decoding: both, as: UTF8.self).replacingOccurrences(of: #""timeout":5"#, with: #""timeout":7"#)
        #expect(throws: HookProblem.modified) { try HookEditor.remove(second, from: Data(changed.utf8), original: foreign) }
    }
}
