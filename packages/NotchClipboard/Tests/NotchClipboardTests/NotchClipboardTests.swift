//
//  NotchClipboardTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import NotchClipboard
import NotchModuleTestSupport
import Testing

@MainActor
@Suite("ClipboardModule")
struct ClipboardModuleTests {
    @Test func declaresItsIDAndPermissions() {
        let module = ClipboardModule()
        #expect(module.id.rawValue == "clipboard")
        #expect(module.permissions == [.pasteboard, .accessibility])
    }

    @Test func declaresItsStaticMetadata() {
        #expect(ClipboardModule.moduleID.rawValue == "clipboard")
        #expect(ClipboardModule().id == ClipboardModule.moduleID)
        #expect(ClipboardModule.networkHosts.isEmpty)
        #expect(ClipboardModule.acknowledgement == nil)
        #expect(!ClipboardModule.acceptsDrops)
    }

    @Test func startLogsOnceAndStartsNothing() throws {
        let recorder = try ContextRecorder(module: "clipboard")
        defer { recorder.tearDown() }
        let module = ClipboardModule()

        try module.start(context: recorder.context)

        #expect(recorder.logs.count == 1)
        #expect(recorder.logs.first?.level == .info)
        #expect(recorder.published.isEmpty)
        #expect(recorder.ended.isEmpty)
        #expect(recorder.permissionRequests.isEmpty)
        #expect(recorder.networkReads == 0)
        module.stop()
    }

    @Test func stopAfterStartIsFine() throws {
        let recorder = try ContextRecorder(module: "clipboard")
        defer { recorder.tearDown() }
        let module = ClipboardModule()

        try module.start(context: recorder.context)
        module.stop()

        #expect(recorder.logs.count == 1)
    }

    @Test func drawsOnlyItsOwnActivities() {
        let module = ClipboardModule()

        #expect(module.compactView(for: ActivityID(module: "clipboard", key: "demo"), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "otherModule", key: "demo"), lane: .trailing) == nil)
    }
}
