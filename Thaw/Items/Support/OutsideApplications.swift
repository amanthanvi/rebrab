//
//  OutsideApplications.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore
import MenuBarModel

/// MB-SEC-025: while Standard hiding's restriction is up, macOS also takes off the bar the items of every app running
/// from outside /Applications (ADR 0014; seen live on macOS 27). Rebrab can't stop that, so Layout says so. It reads
/// the owner's bundle location only: no permission, and nothing is logged.
enum OutsideApplications {
    /// Whether macOS hides this app's items whenever Standard hiding hides anything. Apple's own apps (which follow
    /// macOS's own rule for its items) and Rebrab's bundles are left out, and so is an app whose location isn't known.
    nonisolated static func isAffected(bundlePath: String?, bundleID: String?, ownBundleID: String?) -> Bool {
        guard let bundlePath else { return false }
        let path = (bundlePath as NSString).standardizingPath
        if bundleID?.hasPrefix("com.apple.") == true || path.hasPrefix("/System/") { return false }
        if let bundleID, let ownBundleID, bundleID == ownBundleID || bundleID.hasPrefix(ownBundleID + ".") { return false }
        return !ItemLocation.isUnderApplications(path)
    }

    /// Whether Rebrab itself runs from outside /Applications, so the same rule takes its own icon off the bar whenever
    /// Standard hiding hides anything (seen live on 27.2.1, 2026-11-29: the icon's frame at x = -1 with a fixture in
    /// Hidden, drawn again from /Applications). Nothing Rebrab can do on the bar brings it back.
    nonisolated static func isRebrabAffected(bundlePath: String) -> Bool {
        !ItemLocation.isUnderApplications((bundlePath as NSString).standardizingPath)
    }

    /// Whether the app that made the item runs from outside /Applications.
    @MainActor
    static func isAffected(_ item: MenuBarItem, ownBundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        guard !item.isControlItem, let app = item.sourceApplication else { return false }
        return isAffected(bundlePath: app.bundleURL?.path, bundleID: app.bundleIdentifier, ownBundleID: ownBundleID)
    }

    /// How many apps with an item on the bar run from outside /Applications.
    @MainActor
    static func affectedAppCount(_ items: [MenuBarItem], ownBundleID: String? = Bundle.main.bundleIdentifier) -> Int {
        Set(items.filter { isAffected($0, ownBundleID: ownBundleID) }.compactMap(\.sourcePID)).count
    }
}
