//
//  RevealFitPinnedTrait.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import Thaw
import Testing

/// Runs each test with an inline reveal known to fit, and the Rebrab Bar observed rather than drawn. A reveal on an app
/// state of a test would otherwise read the live screen and macOS's overflow probe (MenuBarSection.revealCapacity): with
/// the overflow active on the Mac the tests run on, it opens the Rebrab Bar instead, the section stays hidden and no
/// confirmation shows. Reaching the Rebrab Bar in a test with this trait is a failure, since nothing here draws it.
nonisolated struct RevealFitPinnedTrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool {
        true
    }

    func provideScope(
        for _: Test,
        testCase _: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        let capacity = RevealCapacity(available: 4000, answer: .inactive, nativeOverflow: false)
        try await MenuBarSection.$capacityForTesting.withValue(capacity) {
            try await MenuBarSection.$rebrabBarForTesting.withValue({ name in
                Issue.record("the reveal of \(name) opened the Rebrab Bar, which a test with a pinned fit never draws")
            }) {
                try await function()
            }
        }
    }
}

extension Trait where Self == RevealFitPinnedTrait {
    /// Reveals fit inline whatever the live bar's overflow is, and never draw the Rebrab Bar (RevealFitPinnedTrait).
    static var revealFitPinned: Self {
        Self()
    }
}
