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

    private func hosted<Content: View>(_ content: Content) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 100)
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
