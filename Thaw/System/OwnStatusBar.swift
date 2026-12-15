//
//  OwnStatusBar.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Whether this process is a Debug run for Xcode previews, or a test run with
/// `TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1`, which the test host sees as `XCODE_RUNNING_FOR_PREVIEWS=1`.
/// AppDelegate skips the app's setup then. A Release build is never one.
nonisolated enum PreviewRun {
    static func isActive(environment: [String: String]) -> Bool {
        #if DEBUG
            environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" || environment["XCODE_RUNNING_FOR_PLAYGROUNDS"] == "1"
        #else
            false
        #endif
    }
}

/// The bar Rebrab puts its own status items in, and the only caller of `NSStatusBar.system.statusItem`
/// and `removeStatusItem` in the app (`OwnStatusBarTests` scans for others).
///
/// It is the system bar, except in a preview run (`PreviewRun`). There it is a bar of its own, so a
/// hosted test that builds a control item, a spacer, a group folder or the Reduced Mode item still gets
/// a real `NSStatusItem` to read. MenuBarAgent still hosts such an item as a scene, but its window is
/// never on screen and it never enters the saved layout (#215). A test that needs the item drawn is `.requiresDrawing` and runs
/// without the flag.
@MainActor
enum OwnStatusBar {
    /// The environment doesn't change while the process runs, so this is decided once.
    private static let isStandIn = PreviewRun.isActive(environment: ProcessInfo.processInfo.environment)

    private static let standIn = NSStatusBar()

    /// The bar for a process with this environment.
    static func bar(environment: [String: String]) -> NSStatusBar {
        PreviewRun.isActive(environment: environment) ? standIn : .system
    }

    /// The bar for this process.
    static var bar: NSStatusBar {
        isStandIn ? standIn : .system
    }

    static func statusItem(withLength length: CGFloat) -> NSStatusItem {
        bar.statusItem(withLength: length)
    }

    /// Removes an item this process made. Every item comes from `bar`, which never changes while the process runs.
    static func remove(_ item: NSStatusItem) {
        bar.removeStatusItem(item)
    }
}
