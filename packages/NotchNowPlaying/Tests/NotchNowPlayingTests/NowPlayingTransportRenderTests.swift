//
//  NowPlayingTransportRenderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
@testable import NotchNowPlaying
import SwiftUI
import Testing

@MainActor
struct NowPlayingTransportRenderTests {
    @Test(arguments: [true, false])
    func musicAndVinylFirstClick(vinyl: Bool) throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        controller.receive(PlayerAnnouncement(player: .spotify, fields: .init(name: "Fixture", state: "Paused"), at: harness.now))
        var presses: [WidgetPlayer] = []
        let activate: @MainActor (WidgetPlayer) -> Void = { presses.append($0) }
        let content = vinyl
            ? AnyView(NowPlayingVinylWidget(controller: controller, style: .init(), activate: activate))
            : AnyView(NowPlayingMusicWidget(controller: controller, style: .init(), activate: activate))
        let host = hosted(content, width: 264, height: 115)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: host.frame.size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let opener = try #require(host.hitTest(NSPoint(x: 22, y: 76)) as? NSButton)
        #expect(opener.acceptsFirstMouse(for: nil))
        #expect(presses.isEmpty)
        opener.performClick(nil)
        #expect(presses.map(\.bundleID) == [ScriptedPlayer.spotify.bundleIdentifier])
        let transport = try #require(transportView(in: host))
        let button = transport.next
        // hitTest uses the superview's unflipped coordinates, while the hosting view itself is flipped.
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: host.superview)
        #expect(host.hitTest(center) === button)
        #expect(harness.requests.isEmpty && harness.scripted.sentInstances.isEmpty)
        harness.running = []
        controller.runningPlayersChanged()
        opener.performClick(nil)
        #expect(presses.count == 1, "A stale press should never open a replacement player")
    }

    @Test func aPlayerMustBeRunningAndMatchItsProcess() throws {
        #expect(WidgetPlayer(track: nil, scripted: nil) == nil)
        let owner = NowPlayingTrack(bundleIdentifier: "com.example.player", processIdentifier: 46, title: "Track", isPlaying: false)
        let direct = try #require(WidgetPlayer(track: owner, scripted: nil))
        #expect(direct.matches(pid: 46, launchedAt: nil))
        #expect(!direct.matches(pid: 47, launchedAt: nil))
        let helper = NowPlayingTrack(bundleIdentifier: "com.example.helper", parentBundleIdentifier: "com.example.browser", processIdentifier: 87, title: "Track", isPlaying: true)
        let parent = try #require(WidgetPlayer(track: helper, scripted: nil))
        #expect(parent.bundleID == "com.example.browser")
        #expect(parent.matches(pid: 90, launchedAt: nil))
        let date = Date()
        let scripted = try #require(WidgetPlayer(track: nil, scripted: .init(player: .music, pid: 49, launchedAt: date)))
        #expect(scripted.matches(pid: 49, launchedAt: date))
        #expect(!scripted.matches(pid: 49, launchedAt: date.addingTimeInterval(2)))
    }

    @Test func theRenderedControlsNameAndKeepTheirDestination() async throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }

        let host = hosted(NowPlayingTransport(controller: controller))
        let rendered = try #require(transportView(in: host))
        let caption = "Controlling Spotify directly. Rebrab asks for permission the first time you use a control."
        #expect(!rendered.caption.isHidden)
        #expect(rendered.caption.stringValue == caption)
        #expect(rendered.next.accessibilityLabel() == "Next in Spotify")
        #expect(rendered.previous.accessibilityLabel() == "Previous in Spotify")
        #expect(rendered.next.isEnabled)
        rendered.next.performClick(nil)
        await settle()
        #expect(harness.scripted.sentInstances.map(\.player) == [.spotify])
        let requests = harness.requests
        harness.running = [.music]
        controller.runningPlayersChanged()
        rendered.next.performClick(nil)
        await settle()
        #expect(harness.requests == requests)
        #expect(harness.scripted.sentInstances.map(\.player) == [.spotify])
    }

    @Test func theRenderedControlsAreDisabledWithoutADestination() throws {
        let controller = ControllerHarness().controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        let host = hosted(NowPlayingTransport(controller: controller))
        let rendered = try #require(transportView(in: host))
        #expect(rendered.next.accessibilityLabel() == "Next")
        #expect(!rendered.next.isEnabled)
    }

    @Test func theRenderedAutomationDenialNamesTheAppAndShowsItsSettingsLink() throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        harness.statuses[.automation(bundleIdentifier: ScriptedPlayer.spotify.bundleIdentifier)] = .denied
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        let host = hosted(NowPlayingTransport(controller: controller))
        let rendered = try #require(transportView(in: host))
        #expect(!rendered.caption.isHidden)
        #expect(rendered.caption.stringValue == "Automation for Spotify is off, so the controls can't reach it.")
        #expect(!rendered.permissionLink.isHidden)
        #expect(rendered.permissionLink.title == "Turn it on")
        #expect(rendered.permissionLink.accessibilityURL() == NowPlayingTrayView.automationSettings)
        #expect(harness.requests.isEmpty)
    }

    @Test func theRenderedSliderNamesTheDestinationAndReflectsAvailability() throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        controller.receive(PlayerAnnouncement(
            player: .spotify,
            fields: .init(name: "Fixture", state: "Paused", lengthMillis: 80_000, position: 20),
            at: harness.now
        ))
        let host = hosted(NowPlayingScrubber(controller: controller))
        let slider = try #require(nativeView(in: host, of: NowPlayingSeekSlider.PointerSlider.self))
        #expect(slider.accessibilityLabel() == "Position in Spotify")
        #expect(slider.isEnabled)

        controller.isAskingForAutomation = true
        let disabledHost = hosted(NowPlayingScrubber(controller: controller))
        let disabled = try #require(nativeView(in: disabledHost, of: NowPlayingSeekSlider.PointerSlider.self))
        #expect(!disabled.isEnabled)
        #expect(harness.requests.isEmpty)
    }

    private func hosted<Content: View>(_ content: Content, width: CGFloat = 400, height: CGFloat = 100) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func transportView(in root: NSView) -> NowPlayingTransportView? {
        nativeView(in: root, of: NowPlayingTransportView.self)
    }

    private func nativeView<Native: NSView>(in root: NSView, of type: Native.Type) -> Native? {
        (root as? Native) ?? root.subviews.lazy.compactMap { nativeView(in: $0, of: type) }.first
    }
}

extension NowPlayingTransportRenderTests {
    @Test(arguments: ScriptedPlayer.allCases)
    func theTrayCanPlayBeforeTheFirstAnnouncement(player: ScriptedPlayer) async throws {
        let harness = ControllerHarness()
        harness.running = [player]
        var lookups = 0
        var services = harness.services
        services.runningPlayers = {
            lookups += 1
            return harness.running
        }
        let controller = NowPlayingController(adapter: nil, services: services)
        controller.start()
        defer { controller.stop() }
        let before = lookups
        let target = try #require(controller.scriptedInstance)
        let host = hosted(NowPlayingTrayView(controller: controller), width: 540, height: 115)
        let rendered = try #require(transportView(in: host))
        #expect(controller.track == nil && lookups == before)
        #expect(harness.requests.isEmpty && harness.scripted.sent.isEmpty && harness.adapterRuns.isEmpty)
        #expect(rendered.playPause.accessibilityLabel() == "Play in \(player.displayName)")
        #expect(rendered.caption.stringValue.contains(player.displayName))
        #expect(rendered.playPause.isEnabled)

        rendered.playPause.performClick(nil)
        await settle()
        #expect(harness.requests == [.automation(bundleIdentifier: player.bundleIdentifier)])
        #expect(harness.scripted.sent.map(\.0) == [.play])
        #expect(harness.scripted.sentInstances == [target])
    }

    @Test func aPressBeforeTheFirstTrackCannotReachAReplacementPlayer() async throws {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        let host = hosted(NowPlayingTrayView(controller: controller), width: 540, height: 115)
        let stale = try #require(transportView(in: host))
        let player = try #require(controller.scriptedInstance)
        harness.scripted.instances[.music] = ScriptedPlayerInstance(player: .music, pid: player.pid, launchedAt: harness.now)
        stale.playPause.performClick(nil)
        await settle()
        harness.running = [.spotify]
        controller.runningPlayersChanged()
        host.layoutSubtreeIfNeeded()
        let replacement = try #require(transportView(in: host))
        #expect(replacement.next.accessibilityLabel() == "Next in Spotify")
        stale.next.performClick(nil)
        await settle()
        #expect(harness.requests.isEmpty && harness.scripted.sent.isEmpty)
    }

    @Test(arguments: [NotchPermissionStatus.notAsked, .denied, .granted])
    func controlsFitWithAScrubberAndWithoutATrack(status: NotchPermissionStatus) throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        harness.statuses[.automation(bundleIdentifier: ScriptedPlayer.spotify.bundleIdentifier)] = status
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        let host = hosted(NowPlayingTrayView(controller: controller), width: 540, height: 115)
        try checkControls(in: host, denied: status == .denied)
        controller.receive(PlayerAnnouncement(
            player: .spotify,
            fields: .init(name: "Track", artist: "Artist", state: "Paused", lengthMillis: 80_000, position: 20),
            at: harness.now
        ))
        host.layoutSubtreeIfNeeded()
        try checkControls(in: host, denied: status == .denied)
        let slider = try #require(nativeView(in: host, of: NowPlayingSeekSlider.PointerSlider.self))
        #expect(host.bounds.contains(slider.convert(slider.bounds, to: host)))
        #expect(slider.isEnabled == (status != .denied))
        #expect(harness.requests.isEmpty && harness.scripted.sent.isEmpty)
    }

    @Test(arguments: [true, false])
    func noScriptedControlsWithoutAScriptedDestination(adapter: Bool) {
        let harness = ControllerHarness()
        let controller = harness.controller(adapter: adapter)
        controller.start()
        defer { controller.stop() }
        let host = hosted(NowPlayingTrayView(controller: controller), width: 540, height: 115)
        #expect(transportView(in: host) == nil)
        #expect(harness.requests.isEmpty && harness.scripted.sent.isEmpty)
    }

    @Test(arguments: [true, false], [NotchPermissionStatus.denied, .notAsked, .granted])
    func controlsFitBesideTheOtherWidget(vinyl: Bool, status: NotchPermissionStatus) async throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        harness.statuses[.automation(bundleIdentifier: ScriptedPlayer.spotify.bundleIdentifier)] = status
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        let activate: @MainActor (WidgetPlayer) -> Void = { _ in Issue.record("A transport press activated a player") }
        let content = vinyl
            ? AnyView(NowPlayingVinylWidget(controller: controller, style: .init(), activate: activate))
            : AnyView(NowPlayingMusicWidget(controller: controller, style: .init(), activate: activate))
        let host = hosted(content, width: 264, height: 115)
        try checkControls(in: host, denied: status == .denied)
        controller.receive(PlayerAnnouncement(
            player: .spotify, fields: .init(name: String(repeating: "Track ", count: 20), artist: "Artist", state: "Paused"), at: harness.now
        ))
        host.layoutSubtreeIfNeeded()
        try checkControls(in: host, denied: status == .denied)
        #expect(harness.requests.isEmpty && harness.scripted.sent.isEmpty)
        let rendered = try #require(transportView(in: host))
        rendered.playPause.performClick(nil)
        await settle()
        #expect(harness.requests.count == (status == .notAsked ? 1 : 0))
        #expect(harness.scripted.sent.map(\.0) == (status == .denied ? [] : [.play]))
    }

    private func checkControls(in host: NSView, denied: Bool) throws {
        let transport = try #require(transportView(in: host))
        #expect(transport.permissionLink.isHidden == !denied)
        #expect(transport.playPause.isEnabled == !denied)
        #expect(transport.playPause.acceptsFirstMouse(for: nil))
        if denied {
            #expect(transport.permissionLink.accessibilityURL() == NowPlayingTrayView.automationSettings)
            #expect(transport.permissionLink.acceptsFirstMouse(for: nil))
        }
        let caption = transport.caption
        let cell = try #require(caption.cell)
        let measured = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: caption.bounds.width, height: 1000))
        #expect(measured.height <= caption.bounds.height)
        #expect(transport.caption.stringValue.contains("Spotify"))
        let parts: [NSView] = [transport.previous, transport.playPause, transport.next, transport.caption, transport.permissionLink]
        for part in parts where !part.isHidden {
            let frame = part.convert(part.bounds, to: host)
            #expect(!frame.isEmpty && host.bounds.contains(frame))
        }
    }
}
