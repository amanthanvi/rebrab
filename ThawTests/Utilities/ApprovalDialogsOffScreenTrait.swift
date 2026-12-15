//
//  ApprovalDialogsOffScreenTrait.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import Thaw
import Testing

/// Runs each test with every approval dialog, and any window the test hands to `SettingsURIApprovalAlert.keepOffScreen`,
/// transparent, passing mouse events through and off every screen. The modal sessions stay real. A test that shows a
/// real dialog never draws on the person's screen or takes their clicks.
nonisolated struct ApprovalDialogsOffScreenTrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool {
        true
    }

    func provideScope(
        for _: Test,
        testCase _: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        SettingsURIApprovalAlert.enterOffScreenScope()
        // Closed however the test ends, so a test that throws can't leave the seam on for later suites.
        defer { SettingsURIApprovalAlert.leaveOffScreenScope() }
        try await function()
    }
}

extension Trait where Self == ApprovalDialogsOffScreenTrait {
    /// Approval dialogs and the test's own windows stay off every screen (ApprovalDialogsOffScreenTrait).
    static var approvalDialogsOffScreen: Self {
        Self()
    }
}
