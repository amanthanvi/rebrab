//
//  BarReadableTrait.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import Thaw
import Testing

/// Runs each test as if Accessibility were trusted and the item cache's last read steady (BarReadGate), so a test of
/// what a capture records needs neither the grant, which a test host lacks, nor a live read. Tests of the gate itself
/// set BarReadGate.override inside, which wins.
nonisolated struct BarReadableTrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool {
        true
    }

    func provideScope(
        for _: Test,
        testCase _: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        try await BarReadGate.$override.withValue(.init(trusted: true, steady: true)) {
            try await function()
        }
    }
}

extension Trait where Self == BarReadableTrait {
    /// Captures read the cache as if the bar could be read (BarReadGate).
    static var barReadable: Self {
        Self()
    }
}
