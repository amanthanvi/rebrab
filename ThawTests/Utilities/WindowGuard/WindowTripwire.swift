//
//  WindowTripwire.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Synchronization
import Testing
@testable import Thaw

/// What a witness replaces, bound for one task, outside the main actor so the exchanged calls (which AppKit runs from any
/// isolation) can read it. By default everything is the real thing.
nonisolated enum TripwireContext {
    /// The inputs and effects a witness replaces.
    struct Hooks: Sendable {
        /// Whether a test is running in this task.
        var isTestCurrent: @Sendable () -> Bool = { Test.current != nil }
        /// Whether this is a preview run (PreviewRun), the flag the gate runs with.
        var isPreviewRun: @Sendable () -> Bool = { PreviewRun.isActive(environment: ProcessInfo.processInfo.environment) }
        /// The window server's list, as the post-order check of a status window reads it.
        var windowList: @Sendable () -> [[String: Any]] = {
            CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        }
        /// The host's windows the window server lists as seen, as a modal session's watch reads them.
        var visibleWindows: @Sendable () -> [WindowScan.Seen] = { WindowScan.visibleWindows() }
        /// A window's class as the runtime names it: AppKit's own, not a test's stand-in of the same Swift name.
        var className: @MainActor @Sendable (NSWindow) -> String = { TripwireContext.systemClassName(of: $0) }
        /// The window a popover put up, which is not its anchor's.
        var popoverWindow: @MainActor @Sendable (NSPopover) -> NSWindow? = { $0.contentViewController?.view.window }
        /// The screens' frames, as the alpha check reads them.
        var screens: @MainActor @Sendable () -> [CGRect] = { NSScreen.screens.map(\.frame) }
        /// What ends a modal session the watch found a window in.
        var abortModal: @MainActor @Sendable () -> Void = { NSApp.abortModal() }
        /// The frontmost app's PID, as FocusCheck reads it.
        var frontmostPID: @MainActor @Sendable () -> pid_t? = { FocusCheck.frontmostPID() }
        /// The key window's class, if any window is key.
        var keyWindowClassName: @MainActor @Sendable () -> String? = { NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } }
        /// Orders the key window out.
        var orderOutKeyWindow: @MainActor @Sendable () -> Void = { NSApp.keyWindow?.orderOut(nil) }
        /// Gives the keys back to the app that had them.
        var deactivate: @MainActor @Sendable () -> Void = { NSApp.deactivate() }
        /// When set, the exchanged calls record that they would run the original, and don't: a witness of a branch that lets a
        /// call through must not activate the host or draw.
        var stub: OriginalStub?
    }

    /// Stands in for the originals: the calls a body made, in order, and what a modal run returns. Inside a stub scope the
    /// tripwire's own corrective effects that go through `original` are recorded too, not made (`orderOut:`, which
    /// `verifyAfterOrdering` uses, and every ordering): a witness must not rely on one taking effect there. `OffDesktop.treat`'s
    /// alpha 0 is among them, since it goes through `setAlphaValue:`, though its mark is made. That fails closed: a window
    /// that was never ordered in is never shown.
    final class OriginalStub: @unchecked Sendable {
        var calls: [String] = []
        var modalRun: (() -> NSApplication.ModalResponse)?
    }

    @TaskLocal static var hooks = Hooks()

    /// A window's class as the system names it, for matching: AppKit's own classes by their name (the runtime's is module
    /// qualified, as `AppKit._NSGlassEffectWindow`, since some are Swift classes there), and a class from anywhere else, a test's
    /// stand-in of the same Swift name included, with a prefix that no system class carries. A class with no image (made at run
    /// time) is not the system's either.
    static func systemClassName(of window: NSWindow) -> String {
        let cls: AnyClass = type(of: window)
        let name = String(describing: cls)
        if let image = class_getImageName(cls), String(cString: image).hasPrefix("/System/") { return name }
        return "(not the system's) \(name)"
    }

    /// Runs the original, or, for a witness, records the call and returns the stand-in.
    static func original<T>(_ name: String, whenStubbed value: @autoclosure () -> T, _ call: () -> T) -> T {
        guard let stub = hooks.stub else { return call() }
        stub.calls.append(name)
        return value()
    }
}

/// A test that orders a window in, or activates the app, would show something to the person at the Mac the tests run on, or
/// take the keys from what they are doing. This exchanges AppKit's ordering and activation calls, once, for ones that look
/// first: inside a test, a window that can be seen (OffDesktop) isn't ordered in, an activation or a Dock icon doesn't
/// happen, a window that could take the keys without being seen doesn't, and the test records an issue naming the window's
/// class. In a preview run (the flag the gate runs with) it judges the same outside a test too, in a run-loop callout that
/// no task-local reaches: such a report is kept and the next trait scope turns it into an issue. It lives in the test bundle
/// only; the app never has it.
@MainActor
enum WindowTripwire {
    /// Suites that draw today, each with the issue that will treat it. A suite on this list is let through, drawing. The list
    /// may only shrink (WindowTripwireAllowlistTests).
    static let allowlist: [String: String] = [:]

    private(set) static var installCount = 0

    /// Who exchanged the methods first, for a witness that the bundle's principal class did, before any test.
    private(set) static var installedBy: String?

    /// Exchanges the implementations. Idempotent: the second call does nothing.
    static func install(by installer: String) {
        guard installCount == 0 else { return }
        installCount += 1
        installedBy = installer
        exchange(NSWindow.self, #selector(NSWindow.orderFront(_:)), #selector(NSWindow.rebrabTripwire_orderFront(_:)))
        exchange(NSWindow.self, #selector(NSWindow.orderFrontRegardless), #selector(NSWindow.rebrabTripwire_orderFrontRegardless))
        exchange(
            NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)),
            #selector(NSWindow.rebrabTripwire_makeKeyAndOrderFront(_:))
        )
        exchange(NSWindow.self, #selector(NSWindow.makeKey), #selector(NSWindow.rebrabTripwire_makeKeyWindow))
        exchange(NSWindow.self, #selector(NSWindow.orderOut(_:)), #selector(NSWindow.rebrabTripwire_orderOut(_:)))
        // A window ordered in at alpha 0 and faded up (ThawBarEntrance's animator) is seen through its alpha.
        exchange(NSWindow.self, #selector(setter: NSWindow.alphaValue), #selector(NSWindow.rebrabTripwire_setAlphaValue(_:)))
        exchange(
            NSWindow.self, #selector(NSWindow.order(_:relativeTo:)),
            #selector(NSWindow.rebrabTripwire_orderWindow(_:relativeTo:))
        )
        // Keep the legacy activation entry point by name. Its Swift spelling is deprecated.
        exchange(
            NSApplication.self, NSSelectorFromString("activateIgnoringOtherApps:"),
            #selector(NSApplication.rebrabTripwire_activateIgnoringOtherApps(_:))
        )
        exchange(
            NSApplication.self, #selector(NSApplication.activate as (NSApplication) -> () -> Void),
            #selector(NSApplication.rebrabTripwire_activate)
        )
        exchange(
            NSApplication.self, #selector(NSApplication.setActivationPolicy(_:)),
            #selector(NSApplication.rebrabTripwire_setActivationPolicy(_:))
        )
        // Paths that show a window without calling an ordering method above.
        exchange(
            NSApplication.self, #selector(NSApplication.runModal(for:)),
            #selector(NSApplication.rebrabTripwire_runModal(for:))
        )
        exchange(NSAlert.self, #selector(NSAlert.runModal), #selector(NSAlert.rebrabTripwire_runAlertModal))
        exchange(NSSavePanel.self, #selector(NSSavePanel.runModal), #selector(NSSavePanel.rebrabTripwire_runPanelModal))
        exchange(
            NSWindow.self, #selector(NSWindow.beginSheet(_:completionHandler:)),
            #selector(NSWindow.rebrabTripwire_beginSheet(_:completionHandler:))
        )
        exchange(
            NSPopover.self, #selector(NSPopover.show(relativeTo:of:preferredEdge:)),
            #selector(NSPopover.rebrabTripwire_show(relativeTo:of:preferredEdge:))
        )
        exchange(
            NSRunningApplication.self, #selector(NSRunningApplication.activate(options:)),
            #selector(NSRunningApplication.rebrabTripwire_activate(options:))
        )
        exchange(
            NSRunningApplication.self, #selector(NSRunningApplication.activate(from:options:)),
            #selector(NSRunningApplication.rebrabTripwire_activate(from:options:))
        )
    }

    /// Each exchanged method's own implementation from before the exchange, by class and selector.
    private static var originals: [String: IMP] = [:]

    private static func key(_ cls: AnyClass, _ selector: Selector) -> String {
        "\(cls).\(selector)"
    }

    private static func exchange(_ cls: AnyClass, _ original: Selector, _ replacement: Selector) {
        guard let first = class_getInstanceMethod(cls, original), let second = class_getInstanceMethod(cls, replacement) else {
            preconditionFailure("The tripwire can't find \(original) on \(cls)")
        }
        originals[key(cls, original)] = method_getImplementation(first)
        method_exchangeImplementations(first, second)
    }

    /// Whether the method now runs the tripwire's body rather than its own, which a test can check without calling it.
    static func isExchanged(_ cls: AnyClass, _ selector: Selector) -> Bool {
        guard let before = originals[key(cls, selector)], let method = class_getInstanceMethod(cls, selector) else { return false }
        return method_getImplementation(method) != before
    }

    /// Whether this suite is let through.
    static var isAllowlisted: Bool {
        guard let name = Test.current?.id.nameComponents.first else { return false }
        return allowlist[name] != nil
    }

    typealias Hooks = TripwireContext.Hooks
    typealias OriginalStub = TripwireContext.OriginalStub

    /// What a witness has replaced for this task (TripwireContext).
    static var hooks: Hooks {
        TripwireContext.hooks
    }

    // MARK: - Where a verdict goes

    enum Scope: Equatable {
        /// Judged: no test, not a preview run, or an allowlisted suite.
        case off
        /// A test is running: an issue.
        case test
        /// A preview run, outside any test (a run-loop callout): kept, and the next trait scope turns it into an issue.
        case previewOutsideTest
    }

    static var scope: Scope {
        scope(isTestCurrent: hooks.isTestCurrent(), isPreviewRun: hooks.isPreviewRun(), isAllowlisted: isAllowlisted)
    }

    /// Pure.
    nonisolated static func scope(isTestCurrent: Bool, isPreviewRun: Bool, isAllowlisted: Bool) -> Scope {
        if isTestCurrent { return isAllowlisted ? .off : .test }
        return isPreviewRun ? .previewOutsideTest : .off
    }

    /// Reports kept from outside any test, until a trait scope drains them.
    private nonisolated static let pending = Mutex<[String]>([])

    /// Records an issue in a test; outside one, keeps the report for the next trait scope.
    static func report(_ text: String) {
        switch scope {
        case .test: Issue.record(Comment(rawValue: text))
        case .previewOutsideTest: pending.withLock { $0.append(text) }
        case .off: break
        }
    }

    /// Hands every kept report to `record`, and forgets them.
    nonisolated static func drainPending(record: (String) -> Void) {
        let kept = pending.withLock { reports -> [String] in
            defer { reports = [] }
            return reports
        }
        for text in kept { record("(from outside a test) \(text)") }
    }

    nonisolated static var pendingCount: Int {
        pending.withLock { $0.count }
    }

    // MARK: - Windows

    /// Classes whose windows are never on screen whatever their frame says: the status items of OwnStatusBar, which a hosted
    /// test makes in a bar of the app's own (docs/DEVELOPMENT.md, guarded by OwnStatusBarTests). In a preview run the
    /// window server is asked after each order (`verifyAfterOrdering`), and the scan (WindowsOffDesktopTrait) reports one that
    /// is on screen too.
    static let exemptClassNames: Set<String> = ["NSStatusBarWindow"]

    /// The glass effect window AppKit puts behind an alert: treated, never let through.
    nonisolated static let approvalGlassClassName = "_NSGlassEffectWindow"

    /// Pure: whether an ordered window is the approval dialog's glass window while an approval scope is open. It is a window
    /// AppKit orders itself, in the middle of the session, so it can't be treated beforehand.
    nonisolated static func treatsAsApprovalGlass(className: String, inApprovalScope: Bool) -> Bool {
        inApprovalScope && className == approvalGlassClassName
    }

    /// Whether a window may be ordered in: always outside a test (and outside a preview run) and in an allowlisted suite,
    /// otherwise when it can't be seen. The glass window of an approval dialog is made so first.
    static func permitsOrdering(_ window: NSWindow) -> Bool {
        guard scope != .off else { return true }
        let name = hooks.className(window)
        if exemptClassNames.contains(name) { return true }
        if treatsAsApprovalGlass(className: name, inApprovalScope: SettingsURIApprovalAlert.isKeptOffScreen) {
            OffDesktop.treatOffEveryScreen(window)
            return true
        }
        guard !OffDesktop.isInvisible(window) else { return true }
        report("A \(type(of: window)) was ordered in where it can be seen (alpha \(window.alphaValue)); treat it with OffDesktop.treat first")
        return false
    }

    /// Whether a modal run or a sheet or a popover may put this window up: as for an ordering.
    static func permitsPresenting(_ window: NSWindow?, as what: String) -> Bool {
        guard let window, scope != .off, !OffDesktop.isInvisible(window) else { return true }
        report("A \(type(of: window)) was put up as \(what) where it can be seen (alpha \(window.alphaValue)); a test runs none")
        return false
    }

    /// Pure: whether a window may become the key window. A panel that takes the keys without activating the app may not, wherever
    /// it is: it would take the person's keystrokes while their own app stays frontmost, shown or not. Any other window may:
    /// in a background app it is key in name only.
    nonisolated static func permitsKey(isNonactivating: Bool) -> Bool {
        !isNonactivating
    }

    /// Keys refused, for a witness.
    nonisolated(unsafe) private(set) static var keysRefused = 0

    static func permitsKey(_ window: NSWindow) -> Bool {
        guard scope != .off else { return true }
        let permitted = permitsKey(isNonactivating: window.styleMask.contains(.nonactivatingPanel))
        if !permitted { keysRefused += 1 }
        return permitted
    }

    /// Pure: whether a window's alpha may be set to this value: not above 0 for a window that is ordered in and meets a screen,
    /// which would show it. Lowering it, and setting it on a window that is not ordered in (the ordering is judged then), are fine.
    nonisolated static func permitsAlpha(_ alpha: CGFloat, isOrderedIn: Bool, frame: CGRect, screens: [CGRect]) -> Bool {
        !(alpha > 0 && isOrderedIn && screens.contains { $0.intersects(frame) })
    }

    /// Alphas refused, for a witness.
    nonisolated(unsafe) private(set) static var alphasRefused = 0

    static func permitsAlpha(_ alpha: CGFloat, for window: NSWindow) -> Bool {
        guard scope != .off else { return true }
        let permitted = permitsAlpha(alpha, isOrderedIn: window.isVisible, frame: window.frame, screens: hooks.screens())
        if !permitted {
            alphasRefused += 1
            // Silent for a window the test hid itself (a `dismiss` or a HUD reset on a treated panel); a finding for one that
            // came up at alpha 0 on its own and was faded up: a real fade the test should have routed through a presenter.
            if !OffDesktop.isHiddenByTest(window) {
                report("A \(type(of: window)) was faded up where it can be seen (alpha \(alpha)); it was refused. Route it through a treating presenter (OffDesktop.treat) instead of the real entrance")
            }
        }
        return permitted
    }

    /// After an order the tripwire let through by class: a status item's window mustn't be on screen. A window of that class
    /// can be the real system bar's, and one that is would have shown in the person's menu bar. Only in a preview run: a run
    /// without the flag has the app's own status items on the real bar. A hit is ordered out after it is recorded.
    static func verifyAfterOrdering(_ window: NSWindow) {
        guard scope != .off, hooks.isPreviewRun() else { return }
        let name = hooks.className(window)
        if isExemptWindowOnScreen(className: name, windowNumber: window.windowNumber, snapshot: hooks.windowList(), displays: WindowScan.displayBounds()) {
            report("A \(name) is on screen after it was ordered in; it would show in the menu bar of the Mac the tests run on")
            window.orderOut(nil)
        }
    }

    /// The decision, pure: a window of a let-through class that the window server lists on a display.
    static func isExemptWindowOnScreen(className: String, windowNumber: Int, snapshot: [[String: Any]], displays: [CGRect]) -> Bool {
        exemptClassNames.contains(className) && WindowScan.isOnScreen(windowNumber: windowNumber, in: snapshot, displays: displays)
    }

    /// After a popover is shown: its own window, not its anchor's, mustn't be seen. A hit is closed after it is recorded.
    static func verifyAfterPopover(_ popover: NSPopover) {
        guard scope != .off, let window = hooks.popoverWindow(popover), !OffDesktop.isInvisible(window) else { return }
        report("A \(type(of: window)) popover can be seen (alpha \(window.alphaValue)); a test shows none")
        TripwireContext.original("popover.close", whenStubbed: ()) { popover.close() }
    }

    // MARK: - Activation

    /// Whether the app may be activated: outside a test and in an allowlisted suite only.
    static func permitsActivation() -> Bool {
        guard scope != .off else { return true }
        report("The test host was asked to take the keys; a test activates nothing")
        return false
    }

    /// Whether a policy may be set: a Dock icon (`.regular`) is shown to the person, so inside a test it isn't.
    static func permitsActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool {
        guard policy == .regular, scope != .off else { return true }
        report("The test host was asked to show a Dock icon; a test shows none")
        return false
    }
}

/// A modal session's watch: while a modal runs, the host's windows are read on a timer, and one that became visible and
/// stays so is a fault that ends the session. The intercepts judge a modal's window on entry; a session that fades one in
/// afterwards, or that runs from a run-loop callout, is caught here.
@MainActor
enum ModalWatch {
    /// Pure: the windows seen now and on the tick before, that were not visible when the session began.
    static func hits(visible: [Int], previous: Set<Int>, baseline: Set<Int>) -> Set<Int> {
        Set(visible).intersection(previous).subtracting(baseline)
    }

    /// A running watch; `end()` stops it. The timer is the main run loop's, and the session ends on the main thread.
    final class Session: @unchecked Sendable {
        fileprivate var timer: Timer?
        func end() {
            timer?.invalidate()
            timer = nil
        }
    }

    /// Starts the watch for a session: nil outside a test and a preview run. End the returned session when the modal returns. It
    /// reports and aborts once: the first hit ends the watch.
    static func begin(what: String) -> Session? {
        guard WindowTripwire.scope != .off else { return nil }
        let hooks = WindowTripwire.hooks
        let baseline = Set(hooks.visibleWindows().map(\.number))
        var previous: Set<Int> = []
        let session = Session()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [session] _ in
            MainActor.assumeIsolated {
                let seen = hooks.visibleWindows().map(\.number)
                let hit = hits(visible: seen, previous: previous, baseline: baseline)
                previous = Set(seen)
                guard !hit.isEmpty else { return }
                session.end()
                WindowTripwire.report("The test host has window \(hit.sorted().map(String.init).joined(separator: ", ")) where it can be seen while \(what) runs; the session is ended")
                hooks.abortModal()
            }
        }
        session.timer = timer
        // Common modes include the modal panel mode a session runs in.
        RunLoop.current.add(timer, forMode: .common)
        return session
    }
}

extension NSWindow {
    @objc func rebrabTripwire_orderFront(_ sender: Any?) {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsOrdering(self) }) else { return }
        TripwireContext.original("orderFront", whenStubbed: ()) { rebrabTripwire_orderFront(sender) }
        MainActor.assumeIsolated { WindowTripwire.verifyAfterOrdering(self) }
    }

    @objc func rebrabTripwire_orderFrontRegardless() {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsOrdering(self) }) else { return }
        TripwireContext.original("orderFrontRegardless", whenStubbed: ()) { rebrabTripwire_orderFrontRegardless() }
        MainActor.assumeIsolated { WindowTripwire.verifyAfterOrdering(self) }
    }

    @objc func rebrabTripwire_makeKeyAndOrderFront(_ sender: Any?) {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsOrdering(self) }) else { return }
        // The key half is refused for a panel that would take the keys unseen; the window is ordered in, as asked.
        if MainActor.assumeIsolated({ WindowTripwire.permitsKey(self) }) {
            TripwireContext.original("makeKeyAndOrderFront", whenStubbed: ()) { rebrabTripwire_makeKeyAndOrderFront(sender) }
        } else {
            orderFront(sender)
        }
        MainActor.assumeIsolated { WindowTripwire.verifyAfterOrdering(self) }
    }

    @objc(rebrabTripwire_makeKeyWindow) func rebrabTripwire_makeKeyWindow() {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsKey(self) }) else { return }
        TripwireContext.original("makeKeyWindow", whenStubbed: ()) { rebrabTripwire_makeKeyWindow() }
    }

    @objc(rebrabTripwire_orderOut:) func rebrabTripwire_orderOut(_ sender: Any?) {
        // Ordering out is always fine; a witness records it.
        TripwireContext.original("orderOut", whenStubbed: ()) { rebrabTripwire_orderOut(sender) }
    }

    @objc(rebrabTripwire_setAlphaValue:) func rebrabTripwire_setAlphaValue(_ alpha: CGFloat) {
        // Refused, not reported: the window stays at the alpha it has, and nothing is drawn.
        // Main-actor on purpose: an off-main raise traps in the isolation check before anything is shown (#477 N-c).
        guard MainActor.assumeIsolated({ WindowTripwire.permitsAlpha(alpha, for: self) }) else { return }
        TripwireContext.original("setAlphaValue", whenStubbed: ()) { rebrabTripwire_setAlphaValue(alpha) }
    }

    @objc(rebrabTripwire_orderWindow:relativeTo:) func rebrabTripwire_orderWindow(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        // Ordering out is always fine.
        guard place == .out || MainActor.assumeIsolated({ WindowTripwire.permitsOrdering(self) }) else { return }
        TripwireContext.original("orderWindow", whenStubbed: ()) { rebrabTripwire_orderWindow(place, relativeTo: otherWin) }
        if place != .out { MainActor.assumeIsolated { WindowTripwire.verifyAfterOrdering(self) } }
    }
}

extension NSApplication {
    @objc(rebrabTripwire_activateIgnoringOtherApps:) func rebrabTripwire_activateIgnoringOtherApps(_ flag: Bool) {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsActivation() }) else { return }
        TripwireContext.original("activateIgnoringOtherApps", whenStubbed: ()) { rebrabTripwire_activateIgnoringOtherApps(flag) }
    }

    @objc(rebrabTripwire_activate) func rebrabTripwire_activate() {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsActivation() }) else { return }
        TripwireContext.original("activate", whenStubbed: ()) { rebrabTripwire_activate() }
    }

    @objc(rebrabTripwire_setActivationPolicy:) func rebrabTripwire_setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsActivationPolicy(policy) }) else { return false }
        return TripwireContext.original("setActivationPolicy", whenStubbed: true) { rebrabTripwire_setActivationPolicy(policy) }
    }
}

extension NSRunningApplication {
    @objc func rebrabTripwire_activate(options: NSApplication.ActivationOptions) -> Bool {
        // Only the current app: another app's activation is the system's, and a test doesn't ask for it.
        guard self == NSRunningApplication.current else { return rebrabTripwire_activate(options: options) }
        guard MainActor.assumeIsolated({ WindowTripwire.permitsActivation() }) else { return false }
        return TripwireContext.original("activate(options:)", whenStubbed: true) { rebrabTripwire_activate(options: options) }
    }

    @objc(rebrabTripwire_activateFromApplication:options:) func rebrabTripwire_activate(
        from application: NSRunningApplication, options: NSApplication.ActivationOptions
    ) -> Bool {
        guard self == NSRunningApplication.current else { return rebrabTripwire_activate(from: application, options: options) }
        guard MainActor.assumeIsolated({ WindowTripwire.permitsActivation() }) else { return false }
        return TripwireContext.original("activate(from:options:)", whenStubbed: true) { rebrabTripwire_activate(from: application, options: options) }
    }
}

extension NSApplication {
    @objc(rebrabTripwire_runModalForWindow:) func rebrabTripwire_runModal(for window: NSWindow) -> NSApplication.ModalResponse {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsPresenting(window, as: "a modal") }) else { return .abort }
        let watch = MainActor.assumeIsolated { ModalWatch.begin(what: "a modal") }
        defer { watch?.end() }
        return TripwireContext.original("runModal(for:)", whenStubbed: TripwireContext.hooks.stub?.modalRun?() ?? .stop) { rebrabTripwire_runModal(for: window) }
    }
}

extension NSAlert {
    @objc(rebrabTripwire_runAlertModal) func rebrabTripwire_runAlertModal() -> NSApplication.ModalResponse {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsPresenting(window, as: "an alert") }) else { return .abort }
        let watch = MainActor.assumeIsolated { ModalWatch.begin(what: "an alert") }
        defer { watch?.end() }
        return TripwireContext.original("alert.runModal", whenStubbed: TripwireContext.hooks.stub?.modalRun?() ?? .stop) { rebrabTripwire_runAlertModal() }
    }
}

extension NSSavePanel {
    @objc(rebrabTripwire_runPanelModal) func rebrabTripwire_runPanelModal() -> NSApplication.ModalResponse {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsPresenting(self, as: "a file panel") }) else { return .abort }
        let watch = MainActor.assumeIsolated { ModalWatch.begin(what: "a file panel") }
        defer { watch?.end() }
        return TripwireContext.original("panel.runModal", whenStubbed: TripwireContext.hooks.stub?.modalRun?() ?? .stop) { rebrabTripwire_runPanelModal() }
    }
}

extension NSWindow {
    @objc(rebrabTripwire_beginSheet:completionHandler:) func rebrabTripwire_beginSheet(
        _ sheet: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)?
    ) {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsPresenting(sheet, as: "a sheet") }) else {
            handler?(.abort)
            return
        }
        TripwireContext.original("beginSheet", whenStubbed: ()) { rebrabTripwire_beginSheet(sheet, completionHandler: handler) }
    }
}

extension NSPopover {
    @objc(rebrabTripwire_showRelativeToRect:ofView:preferredEdge:) func rebrabTripwire_show(
        relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge
    ) {
        guard MainActor.assumeIsolated({ WindowTripwire.permitsPresenting(view.window, as: "a popover") }) else { return }
        TripwireContext.original("popover.show", whenStubbed: ()) { rebrabTripwire_show(relativeTo: rect, of: view, preferredEdge: preferredEdge) }
        // The anchor may be treated while the popover's own window is not.
        MainActor.assumeIsolated { WindowTripwire.verifyAfterPopover(self) }
    }
}
