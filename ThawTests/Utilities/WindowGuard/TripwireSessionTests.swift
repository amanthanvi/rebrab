//
//  TripwireSessionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// The tripwire's judgments of a session (an approval dialog's windows, a modal, a popover), of the keys and of the Dock icon,
/// each on windows that are never ordered in, with the originals replaced where a call would draw or activate the host.
private final class FakeGlassWindow: NSPanel {}
private final class FakeAlertPanel: NSPanel {}

private final class Count: @unchecked Sendable {
    var value = 0
}

/// A window the tripwire takes for ordered in, though it never is.
private final class OrderedInFake: NSPanel {
    override var isVisible: Bool {
        true
    }
}

/// What a stubbed window server shows on each read.
private final class Sightings: @unchecked Sendable {
    var reads = 0
    var aborts = 0
    let script: [Int]
    init(_ script: [Int]) { self.script = script }
    func next() -> [WindowScan.Seen] {
        defer { reads += 1 }
        return script.map { WindowScan.Seen(number: $0, layer: 0, alpha: 1, bounds: CGRect(x: 10, y: 10, width: 1, height: 1)) }
    }
}

@MainActor
@Suite("The tripwire judges a session, the keys and the Dock icon", .serialized, .windowsOffDesktop)
struct TripwireSessionTests {
    private static func recorded(_ text: String) -> @Sendable (Issue) -> Bool {
        { issue in issue.comments.contains { $0.rawValue.contains(text) } }
    }

    /// The runtime names AppKit gives these windows, for the stand-ins.
    private static func naming(_ hooks: inout WindowTripwire.Hooks) {
        hooks.className = {
            if $0 is FakeGlassWindow { return "_NSGlassEffectWindow" }
            if $0 is FakeAlertPanel { return "_NSAlertPanel" }
            return NSStringFromClass(type(of: $0))
        }
    }

    private func glass() -> FakeGlassWindow {
        TripwireWitness.panel { FakeGlassWindow(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
    }

    private func offEveryScreen(_ window: NSWindow) -> Bool {
        !NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }

    private func spin(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    // MARK: - The approval dialog's windows

    @Test("The glass window of an approval dialog is treated and moved off every screen, then let through")
    func approvalGlassIsTreated() {
        SettingsURIApprovalAlert.enterOffScreenScope()
        defer { SettingsURIApprovalAlert.leaveOffScreenScope() }
        let window = glass()
        let permitted = TripwireWitness.with(Self.naming) { WindowTripwire.permitsOrdering(window) }
        #expect(permitted)
        #expect(window.alphaValue == 0 && window.ignoresMouseEvents, "treated")
        #expect(offEveryScreen(window), "and off every screen")
    }

    @Test("The same window outside an approval scope is refused, and the alert's panel is never waved through by name")
    func approvalGlassNeedsAScope() {
        #expect(!WindowTripwire.treatsAsApprovalGlass(className: "_NSGlassEffectWindow", inApprovalScope: false))
        #expect(!WindowTripwire.treatsAsApprovalGlass(className: "_NSAlertPanel", inApprovalScope: true))
        #expect(!WindowTripwire.treatsAsApprovalGlass(className: "NSPanel", inApprovalScope: true))
        #expect(WindowTripwire.treatsAsApprovalGlass(className: "_NSGlassEffectWindow", inApprovalScope: true))

        let outside = glass()
        withKnownIssue("a glass window outside a scope", {
            #expect(!TripwireWitness.with(Self.naming) { WindowTripwire.permitsOrdering(outside) })
        }, matching: Self.recorded("was ordered in where it can be seen"))

        SettingsURIApprovalAlert.enterOffScreenScope()
        defer { SettingsURIApprovalAlert.leaveOffScreenScope() }
        let panel = TripwireWitness.panel { FakeAlertPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        withKnownIssue("an alert panel in a scope, still visible", {
            #expect(!TripwireWitness.with(Self.naming) { WindowTripwire.permitsOrdering(panel) })
        }, matching: Self.recorded("was ordered in where it can be seen"))
    }

    // MARK: - Outside a test, and a modal's session

    @Test("What a verdict does: an issue in a test, kept in a preview run outside one, nothing otherwise")
    func scopeDecision() {
        #expect(WindowTripwire.scope(isTestCurrent: true, isPreviewRun: false, isAllowlisted: false) == .test)
        #expect(WindowTripwire.scope(isTestCurrent: true, isPreviewRun: true, isAllowlisted: true) == .off)
        #expect(WindowTripwire.scope(isTestCurrent: false, isPreviewRun: true, isAllowlisted: false) == .previewOutsideTest)
        #expect(WindowTripwire.scope(isTestCurrent: false, isPreviewRun: false, isAllowlisted: false) == .off)
    }

    @Test("In a preview run, outside any test, a visible modal is refused and kept; the next scope drains it")
    func keptOutsideATest() {
        var older: [String] = []
        WindowTripwire.drainPending { older.append($0) }
        defer { for text in older { Issue.record(Comment(rawValue: text)) } }
        let window = glass()
        let allowed = TripwireWitness.with({ $0.isTestCurrent = { false }; $0.isPreviewRun = { true } }) {
            WindowTripwire.permitsPresenting(window, as: "a modal")
        }
        #expect(!allowed, "refused, though no test is running in this task")
        #expect(WindowTripwire.pendingCount == 1)
        var drained: [String] = []
        WindowTripwire.drainPending { drained.append($0) }
        #expect(drained.count == 1 && drained[0].contains("was put up as a modal where it can be seen"))
        #expect(WindowTripwire.pendingCount == 0, "and drained once")

        let outsideBoth = TripwireWitness.with({ $0.isTestCurrent = { false }; $0.isPreviewRun = { false } }) {
            WindowTripwire.permitsPresenting(window, as: "a modal")
        }
        #expect(outsideBoth, "outside a test and a preview run nothing is judged")
        #expect(WindowTripwire.pendingCount == 0)
    }

    @Test("A window seen on two reads in a row that wasn't visible when the session began is a hit")
    func watchDecision() {
        #expect(ModalWatch.hits(visible: [5], previous: [5], baseline: []) == [5])
        #expect(ModalWatch.hits(visible: [5], previous: [], baseline: []).isEmpty, "seen once only: a keeper may be about to hide it")
        #expect(ModalWatch.hits(visible: [5], previous: [5], baseline: [5]).isEmpty, "visible before the session began")
        #expect(ModalWatch.hits(visible: [6], previous: [5], baseline: []).isEmpty)
    }

    @Test("While a modal runs, a window that becomes visible and stays ends the session and is recorded; others don't")
    func watchEndsTheSession() throws {
        try #require(WindowTripwire.isExchanged(NSApplication.self, #selector(NSApplication.runModal(for:))))
        let panel = TripwireWitness.panel { NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        OffDesktop.treat(panel)
        func run(_ sightings: Sightings) -> NSApplication.ModalResponse {
            let stub = WindowTripwire.OriginalStub()
            stub.modalRun = { [self] in
                spin(0.4)
                return .stop
            }
            return TripwireWitness.with({
                $0.stub = stub
                $0.visibleWindows = { sightings.next() }
                $0.abortModal = { sightings.aborts += 1 }
            }) { NSApp.runModal(for: panel) }
        }

        let quiet = Sightings([])
        #expect(run(quiet) == .stop)
        #expect(quiet.aborts == 0 && quiet.reads > 2, "the watch read the window server on its ticks")

        let preexisting = Sightings([77])
        _ = run(preexisting)
        #expect(preexisting.aborts == 0, "a window visible when the session began isn't the session's")
    }

    @Test("A window that appears during the modal ends it")
    func watchFindsANewWindow() throws {
        try #require(WindowTripwire.isExchanged(NSApplication.self, #selector(NSApplication.runModal(for:))))
        let panel = TripwireWitness.panel { NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        OffDesktop.treat(panel)
        final class Later: @unchecked Sendable {
            var reads = 0
            var aborts = 0
        }
        let later = Later()
        let stub = WindowTripwire.OriginalStub()
        stub.modalRun = { [self] in
            spin(0.4)
            return .stop
        }
        let matched = Count()
        withKnownIssue("a window appears during a modal", {
            TripwireWitness.with({
                $0.stub = stub
                // None when the session begins, then one window from the second read on.
                $0.visibleWindows = {
                    defer { later.reads += 1 }
                    return later.reads == 0 ? [] : [WindowScan.Seen(number: 88, layer: 0, alpha: 1, bounds: .zero)]
                }
                $0.abortModal = { later.aborts += 1 }
            }) { _ = NSApp.runModal(for: panel) }
        }, matching: { issue in
            let isMatch = issue.comments.contains { $0.rawValue.contains("where it can be seen while a modal runs") }
            if isMatch { matched.value += 1 }
            return isMatch
        })
        #expect(later.aborts == 1, "the session was ended once")
        #expect(matched.value == 1, "and the window recorded once")
    }

    @Test("An alert's modal run is watched as a modal's is")
    func watchCoversAlerts() throws {
        try #require(WindowTripwire.isExchanged(NSAlert.self, #selector(NSAlert.runModal)))
        let sightings = Sightings([])
        let stub = WindowTripwire.OriginalStub()
        stub.modalRun = { [self] in
            spin(0.3)
            return .stop
        }
        let alert = NSAlert()
        OffDesktop.treat(alert.window)
        TripwireWitness.with({
            $0.stub = stub
            $0.visibleWindows = { sightings.next() }
        }) { _ = alert.runModal() }
        #expect(sightings.reads > 2, "an alert's modal is watched")
    }

    @Test("A visible window put through a modal, an alert, a sheet or a popover is refused at the entry")
    func entryRefusals() throws {
        for (cls, selector): (AnyClass, Selector) in [
            (NSApplication.self, #selector(NSApplication.runModal(for:))), (NSAlert.self, #selector(NSAlert.runModal)),
            (NSWindow.self, #selector(NSWindow.beginSheet(_:completionHandler:))),
            (NSPopover.self, #selector(NSPopover.show(relativeTo:of:preferredEdge:))),
        ] {
            try #require(WindowTripwire.isExchanged(cls, selector), "\(cls) \(selector)")
        }
        func visible() -> NSPanel {
            TripwireWitness.panel(nonactivating: false) { NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        }
        // Everything is built first; only the four calls run with the originals stubbed.
        let modal = visible()
        let alert = NSAlert()
        alert.window.alphaValue = 1
        alert.window.setFrame(NSRect(x: 20, y: 20, width: 100, height: 60), display: false)
        let parent = visible()
        let sheet = visible()
        let anchorWindow = visible()
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        anchorWindow.contentView = anchor
        let popover = NSPopover()
        let stub = WindowTripwire.OriginalStub()
        let seen = Count()
        var responses: [NSApplication.ModalResponse] = []
        withKnownIssue("visible windows put up", {
            TripwireWitness.with({ $0.stub = stub }) {
                responses.append(NSApp.runModal(for: modal))
                responses.append(alert.runModal())
                parent.beginSheet(sheet) { responses.append($0) }
                popover.show(relativeTo: .zero, of: anchor, preferredEdge: .minY)
            }
        }, matching: { issue in
            let isMatch = issue.comments.contains { $0.rawValue.contains("where it can be seen") }
            if isMatch { seen.value += 1 }
            return isMatch
        })
        #expect(responses == [.abort, .abort, .abort], "each refused: \(responses)")
        #expect(stub.calls.isEmpty, "none reached the original: \(stub.calls)")
        #expect(seen.value == 4, "and each was recorded: \(seen.value)")
    }

    // MARK: - Alpha

    @Test("Raising the alpha of a window that is ordered in and meets a screen is refused; anything else is not")
    func alphaDecision() {
        let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
        let onScreen = CGRect(x: 10, y: 10, width: 5, height: 5)
        #expect(!WindowTripwire.permitsAlpha(1, isOrderedIn: true, frame: onScreen, screens: screens))
        #expect(!WindowTripwire.permitsAlpha(0.01, isOrderedIn: true, frame: onScreen, screens: screens))
        #expect(WindowTripwire.permitsAlpha(0, isOrderedIn: true, frame: onScreen, screens: screens), "lowering is fine")
        #expect(WindowTripwire.permitsAlpha(1, isOrderedIn: false, frame: onScreen, screens: screens), "not ordered in: the order is judged")
        #expect(WindowTripwire.permitsAlpha(1, isOrderedIn: true, frame: CGRect(x: -20000, y: 0, width: 5, height: 5), screens: screens))
    }

    @Test("A treated window that is ordered in can't be faded up, and the stand-in original is never reached")
    func alphaIsRefused() throws {
        try #require(WindowTripwire.isExchanged(NSWindow.self, #selector(setter: NSWindow.alphaValue)))
        let shown = TripwireWitness.panel(alpha: 0) { OrderedInFake(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        // Hidden by the test, so its refusal is silent here.
        OffDesktop.markHiddenByTest(shown)
        let stub = WindowTripwire.OriginalStub()
        let before = WindowTripwire.alphasRefused
        TripwireWitness.with({ $0.stub = stub }) { shown.alphaValue = 1 }
        #expect(stub.calls.isEmpty, "refused: \(stub.calls)")
        #expect(WindowTripwire.alphasRefused == before + 1)
        TripwireWitness.with({ $0.stub = stub }) { shown.alphaValue = 0 }
        #expect(stub.calls == ["setAlphaValue"], "lowering reaches the original")
    }

    @Test("A refused fade-up is a finding for a window the test didn't hide itself, and silent for one it did")
    func unhiddenFadeIsReported() throws {
        try #require(WindowTripwire.isExchanged(NSWindow.self, #selector(setter: NSWindow.alphaValue)))
        let own = TripwireWitness.panel(alpha: 0) { OrderedInFake(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        let hidden = TripwireWitness.panel(alpha: 0) { OrderedInFake(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        OffDesktop.markHiddenByTest(hidden)
        #expect(OffDesktop.isHiddenByTest(hidden) && !OffDesktop.isHiddenByTest(own))
        let stub = WindowTripwire.OriginalStub()
        withKnownIssue("a fade-up of a window that came up at alpha 0 on its own", {
            TripwireWitness.with({ $0.stub = stub }) { own.alphaValue = 1 }
        }, matching: Self.recorded("was faded up where it can be seen"))
        // Silent: no issue recorded here (an unexpected one fails the test), and nothing reaches the original.
        TripwireWitness.with({ $0.stub = stub }) { hidden.alphaValue = 1 }
        #expect(stub.calls.isEmpty, "both were refused: \(stub.calls)")
    }

    @Test("The entrance's own fade, on a window judged to be on a screen, is refused every frame, and the window server never sees it")
    func entranceFadeIsRefusedEveryFrame() async throws {
        try #require(WindowTripwire.isExchanged(NSWindow.self, #selector(setter: NSWindow.alphaValue)))
        let panel = TripwireWitness.panel { NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        // Really off every screen, so nothing can be seen; the hook below makes the tripwire judge it as on one. Treated first,
        // so its refusals are silent here.
        panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        OffDesktop.treat(panel)
        let judgedOnScreen = [panel.frame]
        let notify = ThawBarEntrance.visibilityDidChange
        ThawBarEntrance.visibilityDidChange = {}
        defer {
            ThawBarEntrance.visibilityDidChange = notify
            panel.orderOut(nil)
        }
        let refusedBefore = WindowTripwire.alphasRefused
        var samples = 0
        var maxServerAlpha = 0.0
        TripwireWitness.with({ $0.screens = { judgedOnScreen } }) {
            ThawBarEntrance.present(panel, reduceMotion: true)
            let end = Date().addingTimeInterval(0.4)
            while Date() < end {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
                let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(panel.windowNumber)) as? [[String: Any]] ?? []
                for entry in info where (entry[kCGWindowNumber as String] as? Int) == panel.windowNumber {
                    samples += 1
                    maxServerAlpha = max(maxServerAlpha, entry[kCGWindowAlpha as String] as? Double ?? 0)
                }
            }
        }
        #expect(WindowTripwire.alphasRefused - refusedBefore > 1, "more than one frame was refused: \(WindowTripwire.alphasRefused - refusedBefore)")
        #expect(panel.alphaValue == 0, "alpha is 0 after the fade")
        #expect(samples > 0, "the window server listed the window while it was watched")
        #expect(maxServerAlpha == 0, "and its alpha there was 0 throughout: \(maxServerAlpha)")
    }

    @Test("A class made at run time has no image, so it is not the system's, whatever its name")
    func runtimeClassIsNotTheSystems() throws {
        let name = "RebrabTripwireRuntimePanel\(UUID().uuidString.filter(\.isLetter))"
        let cls: AnyClass = try #require(objc_allocateClassPair(NSPanel.self, name, 0))
        objc_registerClassPair(cls)
        try #require(class_getImageName(cls) == nil, "a class made at run time has no image")
        let make = try #require(cls as? NSPanel.Type)
        let window = make.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless], backing: .buffered, defer: true)
        #expect(TripwireContext.systemClassName(of: window).hasPrefix("(not the system's)"), "\(TripwireContext.systemClassName(of: window))")
        #expect(TripwireContext.systemClassName(of: NSPanel()) == "NSPanel")
    }

    // MARK: - The keys

    @Test("A nonactivating panel may never become key; any other window may")
    func keyDecision() {
        #expect(!WindowTripwire.permitsKey(isNonactivating: true))
        #expect(WindowTripwire.permitsKey(isNonactivating: false))
    }

    @Test("makeKey and the key half of makeKeyAndOrderFront are refused for a nonactivating panel, on a screen or off every one")
    func keyIsRefused() throws {
        try #require(WindowTripwire.isExchanged(NSWindow.self, #selector(NSWindow.makeKey)))
        // The originals are stubbed: a guard that failed would record a call here, and take no key.
        let stub = WindowTripwire.OriginalStub()
        let panel = TripwireWitness.panel { NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        OffDesktop.treat(panel)
        let before = WindowTripwire.keysRefused
        TripwireWitness.with({ $0.stub = stub }) { panel.makeKey() }
        #expect(stub.calls.isEmpty, "makeKey did not reach the original: \(stub.calls)")
        #expect(WindowTripwire.keysRefused == before + 1, "makeKey refused")
        TripwireWitness.with({ $0.stub = stub }) { panel.makeKeyAndOrderFront(nil) }
        #expect(stub.calls == ["orderFront"], "the window is ordered in, as asked, and not made key: \(stub.calls)")
        #expect(WindowTripwire.keysRefused == before + 2, "the key half refused")

        // Off every screen too: it would hold the person's keystrokes just the same.
        let farAway = TripwireWitness.panel { NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        farAway.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        let far = WindowTripwire.OriginalStub()
        TripwireWitness.with({ $0.stub = far }) { farAway.makeKey() }
        #expect(far.calls.isEmpty)
        #expect(WindowTripwire.keysRefused == before + 3, "refused off every screen as well")
    }

    @Test("A window that isn't a nonactivating panel is let through to makeKey")
    func otherWindowsMayBeKey() {
        let stub = WindowTripwire.OriginalStub()
        let ordinary = TripwireWitness.fakeWindow(nonactivating: false) { NSWindow(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        let before = WindowTripwire.keysRefused
        TripwireWitness.with({ $0.stub = stub }) { ordinary.makeKey() }
        #expect(stub.calls == ["makeKeyWindow"])
        #expect(WindowTripwire.keysRefused == before)
    }

    // MARK: - A popover's own window

    @Test("A popover whose anchor is treated is judged by its own window: seen, it is closed and recorded")
    func popoverOwnWindowIsJudged() throws {
        try #require(WindowTripwire.isExchanged(NSPopover.self, #selector(NSPopover.show(relativeTo:of:preferredEdge:))))
        let anchorWindow = TripwireWitness.panel { NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }
        OffDesktop.treat(anchorWindow)
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        anchorWindow.contentView = anchor
        let popover = NSPopover()
        let popoverWindow = TripwireWitness.panel { NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true) }

        let seen = WindowTripwire.OriginalStub()
        withKnownIssue("the popover's own window can be seen", {
            TripwireWitness.with({ $0.stub = seen; $0.popoverWindow = { _ in popoverWindow } }) {
                popover.show(relativeTo: .zero, of: anchor, preferredEdge: .minY)
            }
        }, matching: Self.recorded("popover can be seen"))
        #expect(seen.calls == ["popover.show", "popover.close"], "shown by the stand-in original, then closed")

        OffDesktop.treat(popoverWindow)
        let hidden = WindowTripwire.OriginalStub()
        TripwireWitness.with({ $0.stub = hidden; $0.popoverWindow = { _ in popoverWindow } }) {
            popover.show(relativeTo: .zero, of: anchor, preferredEdge: .minY)
        }
        #expect(hidden.calls == ["popover.show"], "a treated popover window is left alone")
    }

    // MARK: - Activation and the Dock icon

    @Test("An activation is refused in a test and passes through outside one, and so does a Dock icon")
    func activationAndPolicy() throws {
        for (cls, selector): (AnyClass, Selector) in [
            (NSApplication.self, #selector(NSApplication.activate as (NSApplication) -> () -> Void)),
            (NSApplication.self, #selector(NSApplication.setActivationPolicy(_:))),
            (NSApplication.self, NSSelectorFromString("activateIgnoringOtherApps:")),
            (NSRunningApplication.self, #selector(NSRunningApplication.activate(options:))),
            (NSRunningApplication.self, #selector(NSRunningApplication.activate(from:options:))),
        ] {
            try #require(WindowTripwire.isExchanged(cls, selector), "\(cls) \(selector)")
        }
        func activations() {
            NSApp.activate()
            // By selector: the Swift spelling is deprecated.
            _ = NSApp.perform(NSSelectorFromString("activateIgnoringOtherApps:"), with: NSNumber(value: true))
            _ = NSRunningApplication.current.activate(options: [])
            _ = NSRunningApplication.current.activate(from: NSRunningApplication.current, options: [])
            _ = NSApp.setActivationPolicy(.regular)
        }

        let refused = WindowTripwire.OriginalStub()
        withKnownIssue("refused in a test", {
            TripwireWitness.with({ $0.stub = refused }) { activations() }
        }, matching: { issue in issue.comments.contains { $0.rawValue.contains("a test activates nothing") || $0.rawValue.contains("a test shows none") } })
        #expect(refused.calls.isEmpty, "nothing reached the original")

        let passed = WindowTripwire.OriginalStub()
        TripwireWitness.with({ $0.stub = passed; $0.isTestCurrent = { false }; $0.isPreviewRun = { false } }) { activations() }
        #expect(passed.calls == [
            "activate", "activateIgnoringOtherApps", "activate(options:)", "activate(from:options:)", "setActivationPolicy",
        ])
    }

    @Test("A Dock icon is refused in a test, other policies are not")
    func dockIcon() {
        withKnownIssue("a Dock icon in a test", {
            #expect(!WindowTripwire.permitsActivationPolicy(.regular))
        }, matching: Self.recorded("a test shows none"))
        #expect(WindowTripwire.permitsActivationPolicy(.accessory))
        #expect(WindowTripwire.permitsActivationPolicy(.prohibited))
    }
}
