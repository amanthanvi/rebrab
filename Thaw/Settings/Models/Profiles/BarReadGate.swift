//
//  BarReadGate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Whether the item cache can stand for the bar when a layout is captured from it (ONB-016, G1). Without Accessibility
/// the item walk reads nothing and the cache holds only what it kept from older reads, so a profile, a backup or a
/// swap captured from it would record a bar that isn't there.
nonisolated enum BarReadability: Equatable, Sendable {
    /// Accessibility is trusted and the cache's last read was steady.
    case readable
    /// This process isn't trusted for Accessibility right now.
    case untrusted
    /// No read yet, or the last one missed apps whose items aren't known or filled gaps from older items. A read that
    /// missed only a hung app whose items are known is steady, so one slow app never stops a save.
    case notSteady

    static func of(trusted: Bool, steady: Bool) -> Self {
        guard trusted else { return .untrusted }
        return steady ? .readable : .notSteady
    }
}

/// A capture refused because the bar can't be read (BarReadability).
nonisolated enum ProfileCaptureError: LocalizedError, Equatable {
    case barUnreadable(BarReadability)

    var errorDescription: String? {
        switch self {
        case .barUnreadable(.untrusted):
            String(localized: "\(Constants.displayName) can’t read the menu bar without Accessibility, so nothing was saved. Turn \(Constants.displayName) on in System Settings \(Constants.menuArrow) Privacy & Security \(Constants.menuArrow) Accessibility, then try again.")
        case .barUnreadable:
            String(localized: "\(Constants.displayName) is still reading the menu bar, so nothing was saved. Try again in a moment.")
        }
    }
}

/// Where tests set the gate's inputs, so a test host without Accessibility can capture.
nonisolated enum BarReadGate {
    struct Override: Sendable {
        var trusted: Bool
        /// Nil reads the cache's own record.
        var steady: Bool?
    }

    /// Nil, outside tests, reads the system and the cache.
    @TaskLocal static var override: Override?
}

extension MenuBarItemManager {
    /// Whether a layout may be captured from the cache now: Accessibility read live (preflight only, never a prompt),
    /// and the cache's last read steady.
    var barReadability: BarReadability {
        let override = BarReadGate.override
        let trusted = override?.trusted ?? AXHelpers.isProcessTrusted()
        let steady = cacheCycleState.lastRead.isSteady(atTrust: AccessibilityTrustGeneration.current)
        return .of(trusted: trusted, steady: override?.steady ?? steady)
    }

    /// Throws ProfileCaptureError.barUnreadable unless the bar is readable.
    func requireReadableBar() throws {
        let readability = barReadability
        guard readability == .readable else { throw ProfileCaptureError.barUnreadable(readability) }
    }
}

extension ProfileManager {
    /// Everything a profile captures from the running app, its layout read from the bar now. Throws
    /// ProfileCaptureError.barUnreadable when the bar can't be read.
    func capturedContent(from appState: AppState) throws -> ProfileContent {
        try capturedContent(from: appState, menuBarLayout: currentLayoutSnapshot(from: appState))
    }
}
