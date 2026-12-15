//
//  MenuBarMechanism+Restart.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension MenuBarMechanism {
    /// MenuBarAgent came back as a new process. Standard installs its assertion again, since the new agent may
    /// not hold the old one; Per-app's switches live in Control Center's preferences and need nothing.
    /// A new agent still starting can refuse the first activation, so a failure is retried after these waits.
    /// - Parameter installing: what is installed in place of the old assertion; nil reinstalls it.
    func menuBarAgentRestarted(
        retryAfter waits: [Duration] = [.milliseconds(300), .seconds(1), .seconds(2)],
        installing: (@MainActor () async throws -> Void)? = nil
    ) async {
        guard isHidingAllowed, isAccessibilityTrusted() else { return }
        // Until an attempt lands, a launch can't count on the assertion: it settles as it did before #231.
        standard.noteAssertionUncertain()
        var landed = false
        await Self.retrying(
            after: waits,
            // Per-app's switches live in Control Center's preferences, and a mode switch or Accessibility loss ends it.
            while: { [weak self] in
                !Task.isCancelled && self?.standDownReason == nil && self?.mode == .standard && self?.isAccessibilityTrusted() == true
            },
            attempt: { [weak self] in
                guard let self, isAccessibilityTrusted() else { return }
                if let installing {
                    try await installing()
                } else if try await standard.reinstall() {
                    diagLog.info("MenuBarAgent restarted: assessment assertion installed again")
                }
                guard isAccessibilityTrusted() else {
                    standard.stop()
                    return
                }
                landed = true
            },
            failed: { [weak self] error in
                self?.lastHidingError = "\(error)"
                self?.diagLog.error("MenuBarAgent restarted: installing the assertion again failed: \(error)")
            },
            // A later attempt landed: the error an earlier one left no longer holds.
            recovered: { [weak self] in self?.lastHidingError = nil }
        )
        if landed, isAccessibilityTrusted() { standard.noteAssertionReinstalled() }
    }

    /// Runs attempt now and again after each wait until it doesn't throw, while `shouldGoOn` holds before each try.
    /// `recovered` runs when an attempt lands after one that failed.
    static func retrying(
        after waits: [Duration],
        while shouldGoOn: @MainActor () -> Bool,
        sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        attempt: @MainActor () async throws -> Void,
        failed: @MainActor (any Error) -> Void,
        recovered: @MainActor () -> Void = { /* Nothing to undo. */ }
    ) async {
        var failedBefore = false
        for wait in [Duration.zero] + waits {
            if wait > .zero { await sleep(wait) }
            guard shouldGoOn() else { return }
            do {
                try await attempt()
                if failedBefore { recovered() }
                return
            } catch {
                failedBefore = true
                failed(error)
            }
        }
    }
}
