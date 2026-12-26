//
//  WindowTripwireTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// The tripwire, checked without drawing anything: the windows here are clear and 1 pt wide, and the ones that are ordered
/// in are off every screen or at alpha 0, so a tripwire that failed to refuse one would put nothing a person could see on
/// screen.
/// Stands in for the status items' window class, which the tripwire takes by its runtime name (`Hooks.className`).
private final class NSStatusBarWindow: NSPanel {}

@MainActor
@Suite("Test windows stay off the desktop", .serialized, .windowsOffDesktop)
struct WindowTripwireTests {
    private static let screenFrame = NSRect(x: 0, y: 0, width: 1000, height: 800)

    /// A known issue only when it is the tripwire's own, by its text: an unrelated failure in the same call isn't absorbed.
    private static func recorded(_ text: String) -> @Sendable (Issue) -> Bool {
        { issue in issue.comments.contains { $0.rawValue.contains(text) } }
    }

    /// A clear 1-pt panel at alpha 1 on a screen: as seen by the tripwire, a visible window.
    private func makeVisibleWindow() throws -> NSWindow {
        let screen = try #require(NSScreen.screens.first)
        let window = NSPanel(
            contentRect: CGRect(x: screen.frame.minX + 10, y: screen.frame.minY + 10, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        // Without it AppKit fades the panel out on a display after it is ordered out, and the check after the test sees it.
        window.animationBehavior = .none
        #expect(window.alphaValue == 1)
        return window
    }

    @Test("The bundle's principal class installed the tripwire, once")
    func installedByThePrincipalClass() {
        #expect(TestHostGuard.wasMade, "the test bundle's principal class was made")
        #expect(WindowTripwire.installedBy == "principal class", "and it installed the tripwire, not a trait: \(WindowTripwire.installedBy ?? "nobody")")
        WindowTripwire.install(by: "a witness")
        #expect(WindowTripwire.installCount == 1, "installing again does nothing")
    }

    @Test("A window that can be seen isn't ordered in, and the test records why")
    func refusesAVisibleWindow() throws {
        let window = try makeVisibleWindow()
        defer { window.orderOut(nil) }
        // The originals are stubbed: a refusal that failed would record a call here, and order nothing.
        let stub = WindowTripwire.OriginalStub()
        for order: (NSWindow) -> Void in [
            { $0.orderFront(nil) }, { $0.orderFrontRegardless() }, { $0.makeKeyAndOrderFront(nil) },
            { $0.order(.above, relativeTo: 0) },
        ] {
            withKnownIssue("a visible window is refused", {
                TripwireWitness.with({ $0.stub = stub }) { order(window) }
            }, matching: Self.recorded("was ordered in where it can be seen"))
            #expect(stub.calls.isEmpty, "and it was not ordered in: \(stub.calls)")
            #expect(!window.isVisible)
        }
    }

    @Test("A window treated by OffDesktop is ordered in, and one off every screen is too")
    func permitsAnInvisibleWindow() throws {
        let treated = try makeVisibleWindow()
        defer { treated.orderOut(nil) }
        OffDesktop.treat(treated)
        treated.orderFrontRegardless()
        #expect(treated.isVisible)
        #expect(OffDesktop.isInvisible(treated))

        let far = try makeVisibleWindow()
        defer { far.orderOut(nil) }
        far.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        far.orderFrontRegardless()
        #expect(far.isVisible)
        #expect(OffDesktop.isInvisible(far))
    }

    @Test("Ordering a window out is never refused")
    func orderOutIsPermitted() throws {
        let window = try makeVisibleWindow()
        // Off every screen before it is made opaque, so it is never seen at alpha 1 on a display.
        window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        window.alphaValue = 1
        window.orderOut(nil)
        #expect(!window.isVisible)
    }

    @Test("Every ordering and activation call is exchanged for the tripwire's")
    func everyCallIsExchanged() {
        let calls: [(AnyClass, Selector)] = [
            (NSWindow.self, #selector(NSWindow.orderFront(_:))), (NSWindow.self, #selector(NSWindow.orderFrontRegardless)),
            (NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:))),
            (NSWindow.self, #selector(NSWindow.order(_:relativeTo:))),
            (NSWindow.self, #selector(NSWindow.makeKey)),
            (NSApplication.self, #selector(NSApplication.setActivationPolicy(_:))),
            (NSWindow.self, #selector(NSWindow.orderOut(_:))), (NSWindow.self, #selector(setter: NSWindow.alphaValue)),
            (NSRunningApplication.self, #selector(NSRunningApplication.activate(from:options:))),
            (NSApplication.self, NSSelectorFromString("activateIgnoringOtherApps:")),
            (NSApplication.self, #selector(NSApplication.activate as (NSApplication) -> () -> Void)),
            (NSRunningApplication.self, #selector(NSRunningApplication.activate(options:))),
            (NSApplication.self, #selector(NSApplication.runModal(for:))), (NSAlert.self, #selector(NSAlert.runModal)),
            (NSSavePanel.self, #selector(NSSavePanel.runModal)),
            (NSWindow.self, #selector(NSWindow.beginSheet(_:completionHandler:))),
            (NSPopover.self, #selector(NSPopover.show(relativeTo:of:preferredEdge:))),
        ]
        for (cls, selector): (AnyClass, Selector) in calls {
            #expect(WindowTripwire.isExchanged(cls, selector), "\(cls) \(selector)")
        }
    }

    @Test("Activating the app is refused and recorded inside a test")
    func refusesActivation() {
        // Asked directly: calling the activation itself, were the tripwire gone, would take the keys.
        withKnownIssue("activation is refused", { #expect(!WindowTripwire.permitsActivation()) }, matching: Self.recorded("asked to take the keys"))
    }

    @Test("A modal, a sheet or a popover that can be seen is refused too, and a treated one is not")
    func refusesWhatPresentsAWindow() throws {
        let window = try makeVisibleWindow()
        withKnownIssue(
            "a visible modal is refused", { #expect(!WindowTripwire.permitsPresenting(window, as: "a modal")) },
            matching: Self.recorded("was put up as a modal where it can be seen")
        )
        OffDesktop.treat(window)
        #expect(WindowTripwire.permitsPresenting(window, as: "a modal"))
        #expect(WindowTripwire.permitsPresenting(nil, as: "a popover"))
    }

    @Test("What can be seen: alpha above 0 and a frame meeting a screen")
    func invisibility() {
        let screens = [Self.screenFrame]
        #expect(!OffDesktop.isInvisible(alpha: 1, frame: CGRect(x: 10, y: 10, width: 5, height: 5), screens: screens))
        #expect(OffDesktop.isInvisible(alpha: 0, frame: CGRect(x: 10, y: 10, width: 5, height: 5), screens: screens))
        #expect(OffDesktop.isInvisible(alpha: 1, frame: CGRect(x: -20000, y: -20000, width: 5, height: 5), screens: screens))
        #expect(!OffDesktop.isInvisible(alpha: 0.2, frame: CGRect(x: 990, y: 790, width: 50, height: 50), screens: screens))
    }

    @Test("The window server's list: only this process's windows that can be seen, on a display")
    func scanReadsTheWindowList() {
        func entry(pid: Int32, number: Int, alpha: Double, bounds: CGRect) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: number, kCGWindowAlpha as String: alpha,
                kCGWindowLayer as String: 0, kCGWindowBounds as String: bounds.dictionaryRepresentation,
            ]
        }
        let onScreen = CGRect(x: 100, y: 100, width: 50, height: 50)
        let list = [
            entry(pid: 7, number: 1, alpha: 1, bounds: onScreen),
            entry(pid: 7, number: 2, alpha: 0, bounds: onScreen),
            entry(pid: 7, number: 3, alpha: 1, bounds: CGRect(x: -20000, y: 0, width: 50, height: 50)),
            entry(pid: 8, number: 4, alpha: 1, bounds: onScreen),
        ]
        let seen = WindowScan.seen(in: list, process: 7, displays: [Self.screenFrame])
        #expect(seen.map(\.number) == [1])
    }

    @Test("A status window the window server lists on a display is recorded; one it doesn't list is not")
    func statusWindowDecision() {
        func listed(_ number: Int, alpha: Double = 1, bounds: CGRect = CGRect(x: 10, y: 10, width: 20, height: 20)) -> [[String: Any]] {
            [[kCGWindowNumber as String: number, kCGWindowAlpha as String: alpha, kCGWindowBounds as String: bounds.dictionaryRepresentation]]
        }
        let displays = [Self.screenFrame]
        #expect(WindowTripwire.isExemptWindowOnScreen(className: "NSStatusBarWindow", windowNumber: 5, snapshot: listed(5), displays: displays))
        #expect(!WindowTripwire.isExemptWindowOnScreen(className: "NSStatusBarWindow", windowNumber: 6, snapshot: listed(5), displays: displays))
        #expect(!WindowTripwire.isExemptWindowOnScreen(className: "NSStatusBarWindow", windowNumber: 5, snapshot: listed(5, alpha: 0), displays: displays))
        #expect(!WindowTripwire.isExemptWindowOnScreen(
            className: "NSStatusBarWindow", windowNumber: 5, snapshot: listed(5, bounds: CGRect(x: -9000, y: 0, width: 5, height: 5)), displays: displays
        ))
        #expect(!WindowTripwire.isExemptWindowOnScreen(className: "NSPanel", windowNumber: 5, snapshot: listed(5), displays: displays), "only the let-through class")
    }

    @Test("After a status window is ordered in, in a preview run, the tripwire asks the window server, and records and orders out one that is on screen")
    func statusWindowIsVerifiedAfterOrdering() {
        let window = TripwireWitness.panel { NSStatusBarWindow(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        // Off every screen: it is ordered in below, and never at alpha 1 on a display.
        window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        func listing(_ numbers: [Int]) -> @Sendable () -> [[String: Any]] {
            return {
                let bounds = CGRect(x: 10, y: 10, width: 1, height: 1).dictionaryRepresentation
                return numbers.map { [kCGWindowNumber as String: $0, kCGWindowAlpha as String: 1.0, kCGWindowBounds as String: bounds] }
            }
        }
        func named(_ hooks: inout WindowTripwire.Hooks, listed: [Int], preview: Bool) {
            hooks.className = { $0 is NSStatusBarWindow ? "NSStatusBarWindow" : NSStringFromClass(type(of: $0)) }
            hooks.windowList = listing(listed)
            hooks.isPreviewRun = { preview }
        }

        TripwireWitness.with({ named(&$0, listed: [], preview: true) }) {
            window.orderFrontRegardless()
            #expect(window.isVisible, "a status window is let through by class")
            window.orderOut(nil)
        }
        let number = window.windowNumber
        #expect(number > 0, "a window that has been ordered has a number")
        // Without the preview flag the app's own items are on the real bar: nothing is asked of the window server.
        TripwireWitness.with({ named(&$0, listed: [number], preview: false) }) {
            window.orderFrontRegardless()
            #expect(window.isVisible, "a run without the flag does not judge a status window by the window server")
            window.orderOut(nil)
        }
        withKnownIssue("a status window the window server lists on screen", {
            TripwireWitness.with({ named(&$0, listed: [number], preview: true) }) { window.orderFrontRegardless() }
        }, matching: Self.recorded("is on screen after it was ordered in"))
        #expect(!window.isVisible, "and it is ordered out after the record, so it is not left in the menu bar")
    }

    @Test("A stand-in of the status window's Swift name is not AppKit's class")
    func exemptIsByRuntimeName() {
        let stand = TripwireWitness.panel { NSStatusBarWindow(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        #expect(WindowTripwire.hooks.className(stand) != "NSStatusBarWindow", "a class from the test bundle is marked as not the system's")
        #expect(!WindowTripwire.exemptClassNames.contains(WindowTripwire.hooks.className(stand)))
        #expect(WindowTripwire.hooks.className(NSPanel()) == "NSPanel", "AppKit's own is by its name")
    }

    @Test("Only the status items' window class is let through by name")
    func exemptByNameIsNarrow() {
        #expect(WindowTripwire.exemptClassNames == ["NSStatusBarWindow"])
    }

    @Test("The allowlist of suites that still draw can only shrink")
    func allowlistOnlyShrinks() {
        #expect(WindowTripwire.allowlist.count <= 0, "no suite is let through")
    }
}
