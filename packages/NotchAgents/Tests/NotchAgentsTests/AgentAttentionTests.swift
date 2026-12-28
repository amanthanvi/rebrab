//
//  AgentAttentionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import AppKit
@testable import NotchAgents
import NotchCoreUI
import NotchModuleTestSupport
import Observation
import SwiftUI
import Testing

@MainActor
@Suite("Concurrent agent attention")
struct AgentAttentionTests {
    @MainActor
    private struct Fixture {
        let module = AgentsModule()
        let recorder: ContextRecorder
        let start = ContinuousClock.now
        var defaults: NotchDefaults { recorder.context.defaults }
        var overlays: [Activity] { recorder.published.filter { $0.id.key == "banner" } }

        init() throws {
            recorder = try ContextRecorder(module: "agents")
            for agent in Agent.allCases { defaults.set(true, forKey: agent.installedKey) }
            defaults.set(true, forKey: "finished")
            defaults.set(60, forKey: "attentionDuration")
            try module.start(context: recorder.context)
        }

        func finish() {
            module.stop()
            recorder.tearDown()
        }
    }

    @Test("An immediate attention request upgrades a completion and takes priority at the five-second boundary")
    func priorityEscalation() throws {
        let f = try Fixture()
        defer { f.finish() }
        let module = f.module
        module.receive(try fixtureSignal(.stop), at: f.start)
        #expect(f.overlays.map(\.priority) == [40])
        module.receive(try fixtureSignal(.permission, .codex), at: f.start + .seconds(1))
        #expect(module.banner?.agent == .codex)
        #expect(module.notice == .attention)
        #expect(module.pendingAttention == f.start + .seconds(5))
        #expect(f.overlays.count == 1)
        module.receive(try fixtureSignal(.stop, session: "unrelated"), at: f.start + .seconds(4))
        #expect(module.banner?.phase == .permission)
        #expect(f.overlays.count == 1)
        // A different completion may arrive on the same turn of the run loop as the timer.
        f.recorder.now = f.recorder.now.addingTimeInterval(5)
        module.receive(try fixtureSignal(.stop, session: "another"), at: f.start + .seconds(5))
        #expect(f.overlays.map(\.priority) == [40, 80])
        #expect(f.overlays.last?.expiresAt == f.recorder.now.addingTimeInterval(60))
        #expect(module.pendingAttention == nil)
        #expect(module.notice == .attention)
        #expect(module.primary?.agent == .codex)
        #expect(module.banner?.agent == .codex)
        module.receive(try fixtureSignal(.failure, session: "later"), at: f.start + .seconds(12))
        #expect(f.overlays.count == 2)
        #expect(module.banner?.phase == .permission)
        module.receive(try fixtureSignal(.request, .codex), at: f.start + .seconds(13))
        #expect(module.banner == nil)
        module.receive(try fixtureSignal(.stop, .codex), at: f.start + .seconds(14))
        #expect(f.overlays.map(\.priority) == [40, 80, 40])
        #expect(f.recorder.permissionRequests.isEmpty)
        #expect(f.recorder.networkReads == 0)
        #expect(f.recorder.logs.map(\.message) == ["started"])
    }

    @Test("When the old overlay has already gone, a still-current request wakes without another signal")
    func delayedWake() throws {
        let f = try Fixture()
        defer { f.finish() }
        f.module.receive(try fixtureSignal(.stop), at: f.start)
        f.module.receive(try fixtureSignal(.end), at: f.start + .seconds(1))
        f.module.receive(try fixtureSignal(.permission, .codex), at: f.start + .seconds(2))
        #expect(f.module.notice == nil)
        #expect(f.module.pendingAttention == f.start + .seconds(5))
        f.module.advance(to: f.start + .milliseconds(4999))
        #expect(f.overlays.count == 1)
        f.module.advance(to: f.start + .seconds(5))
        #expect(f.overlays.map(\.priority) == [40, 80])
        #expect(f.module.banner?.agent == .codex)
        #expect(f.module.pendingAttention == nil)
        f.module.advance(to: f.start + .seconds(122))
        #expect(f.module.banner == nil)
        #expect(f.module.primary?.phase == .unconfirmed)
    }

    @Test("The scheduled wake follows the still-waiting agent without another event", .timeLimit(.minutes(1)))
    func scheduledWake() async throws {
        let f = try Fixture()
        defer { f.finish() }
        // The five-second deadline is already past by the time the main actor can run the task.
        let start = f.start - .seconds(6)
        f.module.receive(try fixtureSignal(.stop), at: start)
        f.module.receive(try fixtureSignal(.permission, .codex), at: start + .seconds(1))
        let remaining = try fixtureSignal(.notification, session: "remaining", extra: #", "notification_type":"agent_needs_input""#)
        f.module.receive(remaining, at: start + .seconds(2))
        f.module.receive(try fixtureSignal(.request, .codex), at: start + .seconds(3))
        #expect(f.module.pendingAttention == start + .seconds(5))
        #expect(f.overlays.map(\.priority) == [40])
        // The wake clears the deadline and publishes the banner in the same main-actor turn.
        let deadlines = Observations { f.module.pendingAttention }
        for await deadline in deadlines {
            if deadline == nil { break }
        }
        #expect(f.module.pendingAttention == nil)
        #expect(f.module.banner?.phase == .input)
        #expect(f.module.banner?.agent == .claude)
        #expect(f.overlays.map(\.priority) == [40, 80])
    }

    @Test("A deferred request is discarded if it resolves, expires, loses consent or stops",
          arguments: ["resolved", "expired", "muted", "removed", "disabled", "stopped"])
    func revalidation(_ reason: String) throws {
        let f = try Fixture()
        defer { f.finish() }
        f.module.receive(try fixtureSignal(.stop), at: f.start)
        f.module.receive(try fixtureSignal(.permission, .codex), at: f.start + .seconds(1))
        #expect(f.module.pendingAttention != nil)
        switch reason {
        case "resolved":
            f.module.receive(try fixtureSignal(.request, .codex), at: f.start + .seconds(2))
        case "expired":
            f.module.advance(to: f.start + .seconds(121))
        case "muted":
            f.defaults.set(false, forKey: "attention")
            f.module.disableBanner(.attention)
            f.defaults.set(true, forKey: "attention")
        case "removed":
            f.defaults.set(false, forKey: Agent.codex.installedKey)
        case "disabled":
            f.defaults.set(false, forKey: Agent.codex.enabledKey)
            f.module.reset(.codex)
        default: f.module.stop()
        }
        f.module.advance(to: f.start + .seconds(reason == "expired" ? 130 : 5))
        #expect(f.module.pendingAttention == nil)
        #expect(f.module.notice == nil)
        #expect(f.module.banner == nil)
        #expect(f.overlays.map(\.priority) == [40])
    }

    @Test("Several requests coalesce and the last still-waiting session keeps the banner")
    func coalescing() throws {
        let f = try Fixture()
        defer { f.finish() }
        f.module.receive(try fixtureSignal(.permission, .codex), at: f.start)
        f.module.receive(try fixtureSignal(.notification, extra: #", "notification_type":"agent_needs_input""#), at: f.start + .seconds(1))
        #expect(f.module.rows.filter(\.phase.needsAttention).count == 2)
        #expect(f.module.banner?.phase == .input)
        #expect(f.module.pendingAttention == nil)
        f.module.receive(try fixtureSignal(.stop, .codex), at: f.start + .seconds(2))
        #expect(f.module.banner?.agent == .claude)
        #expect(f.module.notice == .attention)
        f.module.receive(try fixtureSignal(.notification, extra: #", "notification_type":"permission_prompt""#), at: f.start + .seconds(8))
        #expect(f.module.banner?.phase == .permission)
        #expect(f.overlays.map(\.priority) == [80])
        f.module.receive(try fixtureSignal(.end), at: f.start + .seconds(9))
        #expect(f.module.banner == nil)
    }

    @Test("Muting attention leaves optional completion alerts available")
    func optedOut() throws {
        let f = try Fixture()
        defer { f.finish() }
        f.defaults.set(false, forKey: "attention")
        f.module.receive(try fixtureSignal(.permission, .codex), at: f.start)
        f.module.receive(try fixtureSignal(.stop), at: f.start + .seconds(1))
        #expect(f.module.primary?.phase == .permission)
        #expect(f.module.banner?.phase == .done)
        #expect(f.module.pendingAttention == nil)
        #expect(f.overlays.map(\.priority) == [40])
    }

    @Test("The status symbol fits the minimum ear and all sessions remain available in a scrolling tray")
    func compactAndTray() throws {
        let f = try Fixture()
        defer { f.finish() }
        let activity = f.recorder.context.activityID("session")
        let banner = f.recorder.context.activityID("banner")
        for index in 0 ..< 32 {
            let agent: Agent = index.isMultiple(of: 2) ? .claude : .codex
            f.module.receive(try fixtureSignal(.permission, agent, session: "fixture-\(index)"), at: f.start + .milliseconds(index))
        }
        #expect(f.module.rows.count == 32)
        #expect(f.module.rows.allSatisfy { $0.phase.needsAttention })
        #expect(f.module.primary?.number == 32)
        #expect(f.overlays.count == 1)
        for lane in [ActivityLane.leading, .trailing, .center] {
            let view = try #require(f.module.compactView(for: activity, lane: lane))
            let ear = try rendered(view, width: 24, height: 24)
            #expect(ear.width <= 14)
            #expect(ear.height <= 14)
            let roomy = try rendered(view, width: 220, height: 24)
            #expect(roomy.width > ear.width)
        }
        let preview = try #require(f.module.previewView(for: activity))
        _ = try rendered(preview, width: 340, height: 64)
        _ = try rendered(#require(f.module.bannerView(for: banner)), width: 340, height: 64)
        let page = try #require(f.module.trayPage)
        let host = NSHostingView(rootView: page.content())
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 540, height: 115)
        host.layoutSubtreeIfNeeded()
        #expect(host.window == nil)
        let scroll = try #require(scrollView(in: host))
        #expect(host.bounds.contains(scroll.convert(scroll.bounds, to: host)))
        #expect(scroll.contentSize.height > 0)
        // An unattached SwiftUI scroll view does not materialize its document. Measure
        // the actual list separately at the viewport's proposed width.
        let list = ImageRenderer(content: AgentSessionList(rows: f.module.rows))
        list.proposedSize = ProposedViewSize(width: scroll.contentSize.width, height: nil)
        let rows = try #require(list.cgImage)
        #expect(rows.width <= Int(scroll.contentSize.width))
        #expect(rows.height > Int(scroll.contentSize.height))
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private func rendered(_ content: some View, width: CGFloat, height: CGFloat) throws -> CGImage {
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: width, height: height)
        let image = try #require(renderer.cgImage)
        #expect((1 ... Int(width)).contains(image.width))
        #expect((1 ... Int(height)).contains(image.height))
        return image
    }
}
