//
//  ScriptSelectionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@Suite("Permission to run a script automatically")
struct ScriptSelectionTests {
    private func withFile(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ScriptSelection-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "example.scpt")
        try Data("test fixture".utf8).write(to: file)
        try body(file)
    }

    @Test("An enabled hook keeps its settings but loses approval when restored")
    func restored() throws {
        try withFile { file in
            let hook = HookScript(choosing: file, timeoutSeconds: 3)
            #expect(hook.selection?.allows(hook.path) == true)
            let data = try JSONEncoder().encode(hook)
            var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(fields.keys) == ["path", "timeoutSeconds", "isEnabled"])
            fields["selection"] = ["path": file.path]
            let restored = try JSONDecoder().decode(HookScript.self, from: JSONSerialization.data(withJSONObject: fields))
            #expect(restored == HookScript(path: file.path, timeoutSeconds: 3))
            #expect(restored.selection == nil)
            let imported = ProfileAutomation(preHook: hook).disabledUntilApproved
            #expect(imported.preHook == HookScript(path: file.path, timeoutSeconds: 3, isEnabled: false))
            #expect(imported.preHook?.selection == nil)
        }
    }

    @Test("Approval covers only the original path, file and contents")
    func editsAndReplacement() throws {
        try withFile { file in
            let selected = try #require(ScriptSelection(choosing: file))
            let alias = file.deletingLastPathComponent().appending(path: "alias")
            try FileManager.default.linkItem(at: file, to: alias)
            #expect(!selected.allows(alias.path))
            let original = try #require(ScriptSelection(choosing: file))
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data("Test fixture".utf8))
            try handle.close()
            #expect(!original.allows(file.path))
            let edited = try #require(ScriptSelection(choosing: file))
            #expect(edited.allows(file.path))
            try Data("Test fixture".utf8).write(to: file, options: .atomic)
            #expect(!edited.allows(file.path))
            try FileManager.default.removeItem(at: file)
            #expect(ScriptSelection(choosing: file) == nil)
        }
    }

    @Test("Only regular files within the size limit can be approved")
    func fileKinds() throws {
        try withFile { file in
            #expect(ScriptSelection(choosing: file.deletingLastPathComponent()) == nil)
            let pipe = file.appendingPathExtension("pipe")
            try #require(mkfifo(pipe.path, 0o600) == 0)
            #expect(ScriptSelection(choosing: pipe) == nil)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 32 * 1024 * 1024 + 1)
            try handle.close()
            #expect(ScriptSelection(choosing: file) == nil)
        }
    }
}
