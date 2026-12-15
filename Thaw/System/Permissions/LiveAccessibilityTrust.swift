//
//  LiveAccessibilityTrust.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControl
import os

/// Live Accessibility trust check for mutation, hiding, and event-tap boundaries (wringer 01#6, 04#1.4).
/// Always preflights without prompting; tests can bind `overrideForTesting` to flip trust deterministically.
nonisolated enum LiveAccessibilityTrust {
    @TaskLocal static var overrideForTesting: (@Sendable () -> Bool)?

    static func isTrusted() -> Bool {
        overrideForTesting?() ?? AXHelpers.isProcessTrusted(prompt: false)
    }

    /// Captures the current trust generation (plus any task-local test overrides) into a Sendable check
    /// suitable for running under `MechanismLock` and after bookmark-reactivation retries.
    static func makeUnderLockGuard(
        isTrusted: @escaping @Sendable () -> Bool = { LiveAccessibilityTrust.isTrusted() }
    ) -> @Sendable () throws -> Void {
        let admittedGeneration = AccessibilityTrustGeneration.current
        let testingGenLock = AccessibilityTrustGeneration.forTesting
        let testingOverride = overrideForTesting
        return {
            let trusted = testingOverride?() ?? isTrusted()
            let currentGeneration = testingGenLock?.withLock { $0 } ?? AccessibilityTrustGeneration.current
            guard trusted, currentGeneration == admittedGeneration else {
                throw WriteError.unauthorized("Accessibility access was revoked")
            }
        }
    }
}
