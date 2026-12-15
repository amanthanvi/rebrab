//
//  ApprovalSessionWindowSelectionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing

@testable import Thaw

/// Which windows the approval-dialog keeper hides, decided on windows that are never ordered in: the test draws nothing.
@MainActor
@Suite("Approval dialog keeper: which windows go")
struct ApprovalSessionWindowSelectionTests {
    /// A window never shown, with the relations a test sets and nothing the window server would see.
    private final class Stand: NSWindow {
        var standChildren: [NSWindow] = []
        var standParent: NSWindow?
        override var childWindows: [NSWindow]? { standChildren }
        override var parent: NSWindow? {
            get { standParent }
            set { standParent = newValue }
        }
    }

    private func stand() -> Stand {
        Stand(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: true)
    }

    @Test("The alert's children and parent, a stray visible host window and the alert go; a hidden one and a status item's window stay")
    func choosesTheWholeSession() {
        let alert = stand()
        let glass = stand()
        let parent = stand()
        let stray = stand()
        let hidden = stand()
        let statusItem = stand()
        alert.standChildren = [glass]
        alert.standParent = parent
        let shown: Set<ObjectIdentifier> = [ObjectIdentifier(glass), ObjectIdentifier(stray), ObjectIdentifier(statusItem)]
        let chosen = SettingsURIApprovalAlert.windowsToHide(
            alert: alert,
            candidates: [alert, glass, parent, stray, hidden, statusItem],
            isShown: { shown.contains(ObjectIdentifier($0)) },
            className: { $0 === statusItem ? "NSStatusBarWindow" : "SomeWindow" }
        )
        func has(_ window: NSWindow) -> Bool { chosen.contains { $0 === window } }
        #expect(has(alert), "the alert's own window")
        #expect(has(glass), "its child, the glass effect window")
        #expect(has(parent), "its parent")
        #expect(has(stray), "a host window that can be seen, ordered in during the session")
        #expect(!has(hidden), "a window that isn't shown isn't the session's to move")
        #expect(!has(statusItem), "a status item's window stays, the menu bar draws its items there")
        #expect(chosen.count == 4, "each window once: \(chosen.count)")
    }

    @Test("Only a status item's window class is spared")
    func spareOnlyStatusItems() {
        #expect(SettingsURIApprovalAlert.isStatusItemWindow("NSStatusBarWindow"))
        #expect(!SettingsURIApprovalAlert.isStatusItemWindow("_NSGlassEffectWindow"))
        #expect(!SettingsURIApprovalAlert.isStatusItemWindow("_NSAlertPanel"))
    }
}
