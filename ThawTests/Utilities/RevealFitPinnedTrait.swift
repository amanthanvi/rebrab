//
//  RevealFitPinnedTrait.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import Thaw
import Testing

/// Runs each test with the Rebrab Bar observed rather than drawn, for tests about reveals in the menu bar. Their app
/// state says so with opensHiddenItemsInMenuBar(); reaching the Rebrab Bar is then a failure, since nothing here draws it.
nonisolated struct RevealFitPinnedTrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool {
        true
    }

    func provideScope(
        for _: Test,
        testCase _: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        try await MenuBarSection.$rebrabBarForTesting.withValue({ name in
            Issue.record("the reveal of \(name) opened the Rebrab Bar, which this test expects in the menu bar")
        }) {
            try await function()
        }
    }
}

extension Trait where Self == RevealFitPinnedTrait {
    /// Reveals open in the menu bar, and never draw the Rebrab Bar (RevealFitPinnedTrait).
    static var revealFitPinned: Self {
        Self()
    }
}

extension AppState {
    /// Hidden items open in the menu bar on every display, as someone who chose that has it. The default is the Bar.
    func opensHiddenItemsInMenuBar() {
        settings.displaySettings.choosePlacement(.menuBar)
    }
}
