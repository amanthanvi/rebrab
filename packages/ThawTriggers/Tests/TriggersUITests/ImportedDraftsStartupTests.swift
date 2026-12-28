//
//  ImportedDraftsStartupTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// The module starts listening for the drafts ping before it first looks at the key, so a ping that lands in between is not missed.
/// The app delegate can't be started in a test, so this reads its source, the way the app's dispatch inventory tests read theirs.
@Suite("Imported drafts at start-up")
struct ImportedDraftsStartupTests {
    private func launchBody() throws -> [String] {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/ThawTriggers/TriggersAppDelegate.swift")
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        let start = try #require(lines.firstIndex { $0.contains("func applicationDidFinishLaunching(") })
        let end = try #require(lines[(start + 1)...].firstIndex { $0.hasPrefix("    }") })
        return Array(lines[start ... end])
    }

    private func index(of text: String, in lines: [String]) throws -> Int {
        try #require(lines.firstIndex { $0.contains(text) && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }, "\(text) is no longer called at launch")
    }

    @Test("The ping is observed, then the key is read, and both come after the manager exists and before it starts")
    func observeThenAdoptThenStart() throws {
        let lines = try launchBody()
        let made = try index(of: "self.manager = manager", in: lines)
        let observed = try index(of: "observeImportedDrafts(hostBundleIdentifier:", in: lines)
        let adopted = try index(of: "adoptImportedDrafts(from:", in: lines)
        let started = try index(of: "manager.start(", in: lines)
        #expect(made < observed, "The ping's handler reads self.manager")
        #expect(observed < adopted, "Listen first, so a ping between the first read and the listening isn't lost")
        #expect(adopted < started)
    }
}
