//
//  ClipboardPresentationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
@testable import NotchClipboard
import NotchCoreUI
import NotchModuleTestSupport
import SwiftUI
import Testing

@MainActor
@Suite("Protected offscreen browser")
struct ClipboardPresentationTests {
    @Test func settingsAndTrayRequireAnExplicitAction() async throws {
        let recorder = try ContextRecorder(module: "clipboard")
        defer { recorder.tearDown() }
        let fixture = Fixture()
        defer { fixture.remove() }
        let simulated = SimulatedClipboard()
        let history = ClipboardHistory(context: recorder.context, store: fixture.store, io: simulated.io, session: { true })
        let module = ClipboardModule { _ in history }
        try module.start(context: recorder.context)
        defer { module.stop() }
        layout(ClipboardModule.inactiveSettingsView())
        layout(try #require(module.settingsView()))
        let tray = try #require(module.trayPage)
        layout(tray.content(), height: 170)
        #expect(simulated.observations.isEmpty)
        #expect(history.browser.owner == nil)
        history.enable()
        history.configure(\.ignoredApps, to: ["org.example.Test"])
        history.configure(\.itemLimit, to: 12)
        history.configure(\.richText, to: true)
        history.configure(\.images, to: true)
        history.configure(\.files, to: true)
        history.configure(\.deleteAfterDrag, to: true)
        layout(try #require(module.settingsView()))
        #expect(history.browser.owner == nil)
        #expect(simulated.observations.isEmpty)
        recorder.permissionStatus = { _ in .granted }
        await history.poll()
        simulated.copy("Test text for the browser")
        await history.poll()
        layout(tray.content(), height: 170)
        #expect(history.browser.owner == nil)
        let command = try #require(module.menuCommands.first)
        command.perform()
        // Closing or refusing a tray toggle cannot arm a later passive hover.
        layout(tray.content(), height: 170)
        #expect(history.browser.owner == nil)
        let interaction = NotchTrayInteraction(consumePageRequest: { true })
        let host = layout(tray.content().environment(\.notchTrayInteraction, interaction), height: 170)
        host.layoutSubtreeIfNeeded()
        #expect(history.browser.rows.first?.preview == "Test text for the browser")
        #expect(host.window == nil)
        #expect(simulated.writes.isEmpty)
        for failure in [ClipboardFailure.pinSize, .pinLimit, .stale, .unsafePaste, .invalid, .revoked, .failedClear] {
            history.report(failure)
            layout(try #require(module.settingsView()))
        }
        history.setUnlocked(false)
        host.layoutSubtreeIfNeeded()
        #expect(history.browser.rows.isEmpty)
        layout(try #require(module.settingsView()))
    }

    @discardableResult
    private func layout<Content: View>(_ content: Content, height: CGFloat = 900) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(x: 0, y: 0, width: 580, height: height)
        host.layoutSubtreeIfNeeded()
        #expect(host.window == nil)
        #expect(host.fittingSize.height > 0)
        return host
    }
}
