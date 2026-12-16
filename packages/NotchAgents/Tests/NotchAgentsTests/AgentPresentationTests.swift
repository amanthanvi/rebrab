//
//  AgentPresentationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import AppKit
import Foundation
@testable import NotchAgents
import NotchCoreUI
import NotchModuleTestSupport
import SwiftUI
import Testing

@MainActor
@Suite("Agent tray and settings")
struct AgentPresentationTests {
    @Test func notificationsAreOptInAndRateLimited() throws {
        let recorder = try ContextRecorder(module: "agents")
        defer { recorder.tearDown() }
        let module = AgentsModule()
        let defaults = recorder.context.defaults
        defaults.set(true, forKey: Agent.claude.installedKey)
        try module.start(context: recorder.context)
        defer { module.stop() }
        let start = ContinuousClock.now
        module.receive(try fixtureSignal(.request, .codex), at: start)
        #expect(module.rows.isEmpty)
        #expect(module.signals.isEmpty)
        module.receive(try fixtureSignal(.stop), at: start)
        #expect(module.notice == nil)
        defaults.set(true, forKey: "finished")
        defaults.set(600, forKey: "finishedDuration")
        module.receive(try fixtureSignal(.submit, turn: "two"), at: start)
        module.receive(try fixtureSignal(.permission, turn: "two"), at: start)
        #expect(module.notice == .attention)
        module.receive(try fixtureSignal(.stop, turn: "two"), at: start + .seconds(1))
        #expect(module.notice == nil)
        module.receive(try fixtureSignal(.failure, turn: "three"), at: start + .seconds(6))
        #expect(module.notice == .finished)
        #expect(recorder.published.last?.expiresAt == recorder.now.addingTimeInterval(600))
        defaults.set(false, forKey: Agent.claude.enabledKey)
        module.reset(.claude)
        module.receive(try fixtureSignal(.submit, turn: "four"))
        #expect(module.rows.isEmpty)
        #expect(module.signals.isEmpty)
        #expect(module.banner == nil)
        #expect(module.bannerView(for: recorder.context.activityID("other")) == nil)
    }

    @Test func drawsLiveActivitiesAndSettingsOffscreen() throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let recorder = try ContextRecorder(module: "agents")
        defer { recorder.tearDown() }
        let defaults = recorder.context.defaults
        let bookmark = try fixture.root.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let host = AgentsHost(owner: .release, socket: fixture.socket, helper: fixture.helper, support: fixture.support)
        #expect(try host.folder(for: .claude, bookmark: bookmark).lastPathComponent == fixture.root.lastPathComponent)
        for agent in Agent.allCases { defaults.set(bookmark, forKey: agent.bookmarkKey) }
        let module = AgentsModule(host: host)
        try module.start(context: recorder.context)
        defer { module.stop() }
        let page = try #require(module.trayPage)
        layout(page.content())
        layout(AgentsModule.inactiveSettings(host: host, defaults: defaults))
        layout(try #require(module.settingsView()))
        for agent in Agent.allCases { defaults.set(true, forKey: agent.installedKey) }
        layout(page.content())
        layout(AgentsModule.inactiveSettings(host: host, defaults: defaults))
        module.receive(try fixtureSignal(.request, .codex))
        module.receive(try fixtureSignal(.permission))
        #expect(module.rows.count == 2)
        #expect(module.primary?.agent == .claude)
        let activity = recorder.context.activityID("session")
        let banner = recorder.context.activityID("banner")
        layout(try #require(module.compactView(for: activity, lane: .trailing)))
        layout(try #require(module.previewView(for: activity)))
        layout(try #require(module.bannerView(for: banner)))
        module.receive(try fixtureSignal(.notification, session: "two", extra: #", "notification_type":"agent_needs_input""#))
        layout(try #require(module.bannerView(for: banner)))
        layout(page.content())
        layout(try #require(module.settingsView()))
        module.stop()
        #expect(module.trayPage == nil)
        #expect(module.settingsView() == nil)
        #expect(module.previewView(for: ActivityID(module: "other", key: "session")) == nil)
        #expect(defaults.object(forKey: Agent.codex.lastSignalKey) as? Date == recorder.now)
    }

    @Test(arguments: Agent.allCases)
    func confirmationShowsOnlyHookGroups(agent: Agent) throws {
        let fixture = try AgentSandbox()
        defer { fixture.dispose() }
        let installer = try fixture.installer(agent)
        let change = try installer.preview()
        layout(HookPreview(change: change, cancel: {}, confirm: {}))
        try installer.commit(change)
        let removal = try installer.preview()
        layout(HookPreview(change: removal, cancel: {}, confirm: {}))
        try installer.commit(removal)
        let forget = try installer.preview(expectingRemoval: true)
        layout(HookPreview(change: forget, cancel: {}, confirm: {}))
        try installer.commit(installer.preview())
        try FileManager.default.removeItem(at: change.target)
        let leftover = try installer.preview()
        #expect(leftover.action == .cleanup)
        layout(HookPreview(change: leftover, cancel: {}, confirm: {}))
    }

    @Test func allOutcomesHaveGuidance() {
        let problems: [HookProblem] = [
            .invalidJSON, .tooLarge, .alreadyInstalled, .modified, .disabled, .unsafePath,
            .unsupportedCodex, .unsafeTarget, .changed, .backup, .write, .recovery("scratch"),
        ]
        #expect(Set(problems.map(\.message)).count == problems.count)
        let phases: [AgentPhase] = [
            .ready, .working, .permission, .input, .unconfirmed, .background(2),
            .done, .interrupted, .failed, .quiet,
        ]
        #expect(Set(phases.map(\.title)).count == phases.count)
        for phase in phases {
            #expect(NSImage(systemSymbolName: phase.symbol, accessibilityDescription: nil) != nil)
        }
        let unavailable = AgentsHost(mayListen: false)
        #expect(unavailable.owner == nil)
        #expect(unavailable.socket == nil)
    }

    private func layout(_ content: some View) {
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 620)
        host.layoutSubtreeIfNeeded()
        #expect(host.window == nil)
        #expect(host.fittingSize.height > 0)
    }
}
