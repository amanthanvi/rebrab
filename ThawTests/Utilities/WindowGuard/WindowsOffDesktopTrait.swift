//
//  WindowsOffDesktopTrait.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// After each test it covers: no window of the test host that became visible during it can be seen on any display (the
/// window server's list, WindowScan), no window holds the keys, and the host hasn't become the frontmost app. The tripwire
/// (WindowTripwire) stops what it sees being ordered in; this is the check that doesn't depend on which AppKit call did it.
/// `.scratchDefaults` carries it, so most suites have it. Run without the preview flag the app has its own windows and
/// status items, so the scan reads the windows visible at the test's start as a baseline and reports only new ones.
nonisolated struct WindowsOffDesktopTrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool {
        true
    }

    /// Whether this task runs inside the trait's scope, for a witness that a suite that should have it does.
    @TaskLocal static var isActive = false

    /// The scan's verdict: an issue for each window the window server lists as seen that was not already visible when the
    /// test began, each named by number and layer only.
    static func scan(visible: () -> [WindowScan.Seen], baseline: Set<Int> = [], record: (String) -> Void) {
        for window in visible() where !baseline.contains(window.number) {
            record("The test host has window \(window.number) (layer \(window.layer), alpha \(window.alpha)) where it can be seen")
        }
    }

    /// The windows visible when the test begins, by number, which the scan then leaves out: only in a run without the preview
    /// flag, where the app has windows of its own. In a preview run nothing of the host should be visible at any time, so a
    /// window an earlier test or callout left up is reported, whoever left it.
    static func baseline(of visible: [WindowScan.Seen], isPreviewRun: Bool) -> Set<Int> {
        isPreviewRun ? [] : Set(visible.map(\.number))
    }

    /// Turns the reports the tripwire kept from outside any test (a run-loop callout in a preview run) into issues of this test.
    @MainActor
    static func drainIntoIssues() {
        WindowTripwire.drainPending { Issue.record(Comment(rawValue: $0)) }
    }

    /// Pure: the issue for a key window left after a test, by class name only; nil when there is none.
    static func keyWindowIssue(className: String?) -> String? {
        className.map { "A \($0) is the key window after the test: a window holds the keys the person is using" }
    }

    /// Runs `body`; whether it returns or throws, runs `checks` after it, then rethrows. A test that fails a `#require` with a
    /// panel up still has its panel, its focus and its windows checked.
    static func run(_ body: () async throws -> Void, thenChecks checks: () async -> Void) async throws {
        var thrown: Error?
        do { try await body() } catch { thrown = error }
        await checks()
        if let thrown { throw thrown }
    }

    func provideScope(
        for _: Test,
        testCase _: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        await MainActor.run { WindowTripwire.install(by: "trait") }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let hooks = TripwireContext.hooks
        let (frontmostBefore, baseline) = await MainActor.run { () -> (pid_t?, Set<Int>) in
            // A report kept from outside a test, in a callout, is this test's to show.
            Self.drainIntoIssues()
            let frontmost = hooks.frontmostPID()
            // The host frontmost already (an earlier test, or a path nothing intercepts) gives the keys back first, so the
            // test is judged on its own and the strict check measures nothing else.
            if FocusCheck.yieldsAtEntry(frontmost: frontmost, ownPID: ownPID) { hooks.deactivate() }
            // In a preview run nothing should have left the host frontmost: say so, once, as found at the start.
            if let found = FocusCheck.entryIssue(frontmost: frontmost, ownPID: ownPID, isPreviewRun: hooks.isPreviewRun()) {
                Issue.record(Comment(rawValue: found))
            }
            return (frontmost, Self.baseline(of: hooks.visibleWindows(), isPreviewRun: hooks.isPreviewRun()))
        }
        // The app's own panels that a test reaches by name (a confirmation capsule, the display overlays) come up treated.
        try await Self.run({
            try await Self.$isActive.withValue(true) {
                try await RebrabHUD.$presentForTesting.withValue(OffDesktop.treatingPresenter) {
                    try await DisplayIdentifyOverlay.$presentForTesting.withValue(OffDesktop.treatingPresenter) {
                        try await function()
                    }
                }
            }
        }, thenChecks: {
            await MainActor.run {
                Self.drainIntoIssues()
                // A host left frontmost is named if this test did it, and asked to give the keys back whoever did.
                FocusCheck.apply(
                    frontmostBefore: frontmostBefore, frontmostAfter: hooks.frontmostPID(), ownPID: ownPID,
                    record: { Issue.record(Comment(rawValue: $0)) }, yieldKeys: { hooks.deactivate() }
                )
                if let issue = Self.keyWindowIssue(className: hooks.keyWindowClassName()) {
                    Issue.record(Comment(rawValue: issue))
                    hooks.orderOutKeyWindow()
                }
            }
            Self.scan(visible: { hooks.visibleWindows() }, baseline: baseline, record: { Issue.record(Comment(rawValue: $0)) })
        })
    }
}

extension Trait where Self == WindowsOffDesktopTrait {
    /// After the test: no window of the host became visible, none holds the keys, and the host isn't frontmost
    /// (WindowsOffDesktopTrait).
    static var windowsOffDesktop: Self {
        Self()
    }
}
