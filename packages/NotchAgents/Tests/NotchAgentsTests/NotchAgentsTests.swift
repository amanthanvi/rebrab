//
//  NotchAgentsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchAgents
import NotchCoreUI
import NotchModuleTestSupport
import Testing

@MainActor
@Suite("AgentsModule")
struct AgentsModuleTests {
    @Test func declaresItsIDAndPermissions() {
        let module = AgentsModule()
        #expect(module.id.rawValue == "agents")
        #expect(module.permissions == [])
    }

    @Test func declaresItsStaticMetadata() {
        #expect(AgentsModule.moduleID.rawValue == "agents")
        #expect(AgentsModule().id == AgentsModule.moduleID)
        #expect(AgentsModule.networkHosts.isEmpty)
        #expect(AgentsModule.acknowledgement == nil)
        #expect(!AgentsModule.acceptsDrops)
    }

    @Test func startWithoutAHostDoesNotListenOrRequestAccess() throws {
        let recorder = try ContextRecorder(module: "agents")
        defer { recorder.tearDown() }
        let module = AgentsModule()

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
        let recorder = try ContextRecorder(module: "agents")
        defer { recorder.tearDown() }
        let module = AgentsModule()

        try module.start(context: recorder.context)
        module.stop()

        #expect(recorder.logs.count == 1)
    }

    @Test func drawsOnlyItsOwnActivities() {
        let module = AgentsModule()

        #expect(module.compactView(for: ActivityID(module: "agents", key: "demo"), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "otherModule", key: "demo"), lane: .trailing) == nil)
    }
}
