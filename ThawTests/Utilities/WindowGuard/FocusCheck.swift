//
//  FocusCheck.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Whether a test left the test host frontmost, which is the keys taken from what the person at the Mac is using. The
/// decision is a pure function of which app was frontmost before and after, so a witness can feed it stubbed inputs: a real
/// activation is a request macOS may refuse for a background app, and a focus grab when it doesn't.
nonisolated enum FocusCheck {
    struct Verdict: Equatable {
        /// Whether to record an issue.
        let isIssue: Bool
        /// Whether to hand the keys back, right after the issue is recorded.
        let yields: Bool
    }

    /// The decision. By default only a host that became frontmost during the test is at fault, since one that was frontmost
    /// before may have been put there by an earlier test or by the person. `strict` asks that it is never frontmost. The keys
    /// are given back whenever the host is frontmost afterwards, whoever put it there, so no later test inherits them.
    static func verdict(frontmostBefore: pid_t?, frontmostAfter: pid_t?, ownPID: pid_t, strict: Bool = false) -> Verdict {
        let isFrontmost = isHostFrontmost(frontmostAfter, ownPID: ownPID)
        let isFault = isFrontmost && (strict || !isHostFrontmost(frontmostBefore, ownPID: ownPID))
        return Verdict(isIssue: isFault, yields: isFrontmost)
    }

    /// Whether to give the keys back before a test: the host is frontmost already, put there by an earlier test or by
    /// something this check does not cover. The issue stays relative: that test is not blamed.
    static func yieldsAtEntry(frontmost: pid_t?, ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> Bool {
        isHostFrontmost(frontmost, ownPID: ownPID)
    }

    /// Pure: the issue for a host found frontmost when a test begins, in a preview run, where nothing should have left it so.
    /// It says it was found at the start, and that it is not this test's doing; nil otherwise.
    static func entryIssue(frontmost: pid_t?, ownPID: pid_t = ProcessInfo.processInfo.processIdentifier, isPreviewRun: Bool) -> String? {
        guard isPreviewRun, isHostFrontmost(frontmost, ownPID: ownPID) else { return nil }
        return "The test host was already frontmost when this test began (found at the start: an earlier test or a callout left it, not this test); the keys were given back"
    }

    /// Pure: the frontmost app's PID, which is the host's own when the app reports itself active, since the workspace's answer
    /// can lag inside a modal run-loop mode.
    static func effectivePID(workspace: pid_t?, isActive: Bool, ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> pid_t? {
        isActive ? ownPID : workspace
    }

    /// Whether the frontmost app's process is the test host's own.
    static func isHostFrontmost(_ frontmost: pid_t?, ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> Bool {
        frontmost == ownPID
    }

    /// The frontmost app's PID, as the workspace reports it, or the host's own when the app says it is active.
    @MainActor
    static func frontmostPID() -> pid_t? {
        effectivePID(workspace: NSWorkspace.shared.frontmostApplication?.processIdentifier, isActive: NSApp.isActive)
    }

    /// Applies the decision: records the issue, then yields the keys back, each through the effect it is given.
    @discardableResult
    static func apply(
        frontmostBefore: pid_t?,
        frontmostAfter: pid_t?,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        strict: Bool = false,
        record: (String) -> Void,
        yieldKeys: () -> Void
    ) -> Verdict {
        let verdict = verdict(frontmostBefore: frontmostBefore, frontmostAfter: frontmostAfter, ownPID: ownPID, strict: strict)
        if verdict.isIssue { record("The test host is frontmost: the test took the keys from the app in use") }
        if verdict.yields { yieldKeys() }
        return verdict
    }
}
