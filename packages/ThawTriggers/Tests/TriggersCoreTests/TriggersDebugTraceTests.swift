//
//  TriggersDebugTraceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@Suite("The Debug trace file stays in the temporary folder")
struct TriggersDebugTraceTests {
    private let temporary = NSTemporaryDirectory()

    @Test("A file in the temporary folder is taken; anything else, or nothing, isn't")
    func onlyUnderTemporary() {
        let inside = (temporary as NSString).appendingPathComponent("trace.txt")
        #expect(TriggersDebugTrace.fileURL(from: inside)?.lastPathComponent == "trace.txt")
        #expect(TriggersDebugTrace.fileURL(from: nil) == nil)
        #expect(TriggersDebugTrace.fileURL(from: "trace.txt") == nil, "a relative path")
        #expect(TriggersDebugTrace.fileURL(from: "/Users/Shared/trace.txt") == nil)
        #expect(TriggersDebugTrace.fileURL(from: (temporary as NSString).appendingPathComponent("../../trace.txt")) == nil, "climbs out")
        #expect(TriggersDebugTrace.fileURL(from: "/tmp/trace.txt", temporaryDirectory: "/") == nil, "a root temporary folder")
        #expect(TriggersDebugTrace.fileURL(from: temporary) == nil, "the folder itself")
    }

    @Test("The line names no trigger, app or profile")
    @MainActor
    func lineHasNoNames() {
        let manager = TriggersManager(store: UserDefaults(suiteName: "trace.\(UUID().uuidString)")!)
        let line = manager.debugTraceLine()
        #expect(line.contains("triggers=0") && line.contains("awaitingProfile=no engine") && line.contains("runningApps=unknown"))
    }
}
