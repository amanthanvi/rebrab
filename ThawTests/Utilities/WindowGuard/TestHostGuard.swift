//
//  TestHostGuard.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The test bundle's principal class: loading the bundle makes one, which installs the tripwire before any test runs.
@objc(RebrabTestHostGuard)
final class TestHostGuard: NSObject {
    override init() {
        super.init()
        // On the main thread, where XCTest makes it; a trait installs it too (WindowsOffDesktopTrait) if it isn't.
        if Thread.isMainThread { MainActor.assumeIsolated { WindowTripwire.install(by: "principal class") } }
    }
}
