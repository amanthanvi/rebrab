//
//  RevealLockPresentationHostTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#8: a view host's open and close, the placeholder's Unlock for a host that isn't open, and the
/// Layout popover's close, each checked with no window, popover or view on a screen (B-W). The SwiftUI modifier and the
/// popover delegate that call these are pinned by source scan.
@MainActor
@Suite("Reveal lock presentation hosts, without a window", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockPresentationHostTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private let clock = RevealLockClock()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appending(path: path), encoding: .utf8)
    }

    private func granted(_ gate: RevealGate) -> RevealGate.UnlockConfirmation {
        RevealGate.UnlockConfirmation(granted: true, deadline: clock.start + clock.elapsed + .seconds(60), lockEpoch: gate.settings.epoch)
    }

    @Test("A view host's Unlock lasts from its open to its close, and an answer after the close grants nothing")
    func hostOpensAndCloses() async throws {
        let gate = RevealLockFixture.gate(RevealLockScript(), clock, try RevealLockFixture.defaults(), locking: [.hidden])
        let host = RevealLockPresentationHost(gate: gate, id: UUID())
        #expect(!gate.presentations.isOpen(host.id), "not open before it appears")

        host.open()
        #expect(gate.presentations.isOpen(host.id))
        await gate.unlockForPresentation([.hidden], presentationID: host.id) { granted(gate) }
        #expect(!gate.isLocked(.hidden, for: host.id), "unlocked while open")

        host.close()
        #expect(!gate.presentations.isOpen(host.id), "closed as it goes")
        #expect(gate.isLocked(.hidden, for: host.id), "its Unlock ended with it")
        #expect(gate.presentations.grants.isEmpty)
        await gate.unlockForPresentation([.hidden], presentationID: host.id) { granted(gate) }
        #expect(gate.isLocked(.hidden, for: host.id), "a closed host's Unlock asks nothing and grants nothing")
    }

    @Test("The host modifier opens its host as it appears and closes it as it goes")
    func modifierCallsOpenAndClose() throws {
        let file = try source("Thaw/Panels/LayoutBar/LayoutBarLockedPlaceholder.swift")
        let start = try #require(file.range(of: "struct RevealLockPresentation: ViewModifier {"))
        let end = try #require(file[start.upperBound...].range(of: "\n}\n"))
        let modifier = file[start.lowerBound ..< end.lowerBound]
        #expect(modifier.contains("let host = RevealLockPresentationHost(gate: gate, id: id)"))
        #expect(modifier.contains(".onAppear { host.open() }"), "opened as it appears")
        #expect(modifier.contains(".onDisappear { host.close() }"), "closed as it goes")
        #expect(!modifier.contains("presentationOpened") && !modifier.contains("presentationClosed"), "only through the host")
    }

    @Test("Unlock is off for a host that isn't open: none, one never opened, or one that closed")
    func unlockNeedsAnOpenHost() {
        let presentations = RevealLockPresentations()
        let id = UUID()
        #expect(!presentations.isOpen(nil))
        #expect(!presentations.isOpen(id))
        presentations.open(id)
        #expect(presentations.isOpen(id))
        #expect(!presentations.isOpen(UUID()))
        presentations.close(id)
        #expect(!presentations.isOpen(id))
    }

    @Test("The Layout popover's close ends the panel unless show() has already made the next popover")
    func staleCloseLeavesTheNextPopover() {
        let earlier = NSPopover()
        let next = NSPopover()
        #expect(!MenuBarLayoutEditorPanel.closeEndsPanel(closing: earlier, current: next), "an earlier popover's late close")
        #expect(MenuBarLayoutEditorPanel.closeEndsPanel(closing: next, current: next), "the panel's own popover")
        #expect(MenuBarLayoutEditorPanel.closeEndsPanel(closing: earlier, current: nil), "close() already let it go")
        #expect(!MenuBarLayoutEditorPanel.closeEndsPanel(closing: nil, current: next), "a close that names no popover")
    }
}
