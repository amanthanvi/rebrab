//
//  MenuBarManager+MissingItem.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Opening an item by its identifier, and what an item's hotkey says when its item isn't there (HK-018), rather than
/// doing nothing. Out of MenuBarManager.swift, which the lint baseline holds at its size.
extension MenuBarManager {
    /// Resolve from the cache and use shared activation; an absent item, such as a quit app's, says so (HK-018).
    /// - Parameter refusingDuringZen: for a caller any program can reach, a Shortcuts action: the open runs only if Zen
    ///   Mode is off when it starts, or the item is on show then (MB-REV-016).
    func openItem(withIdentifier identifier: String, refusingDuringZen: Bool = false) {
        guard let appState else { return }
        guard let item = appState.itemManager.managedItems.first(
            where: { $0.uniqueIdentifier == identifier }
        ) else {
            Self.openLog.info("Cannot open menu bar item; no live item for that identifier")
            return announceMissingItem(identifier)
        }
        let displayID = NSScreen.screenWithActiveMenuBar?.displayID
        Task {
            if refusingDuringZen, zenRefusesOpen(identifier) { return }
            await appState.itemManager.activate(item: item, on: displayID)
        }
    }

    private static let openLog = DiagLog(category: "MenuBarManager")

    /// Says why the hotkey opened nothing: the item's app isn't running, or it runs and its item isn't in the bar.
    func announceMissingItem(_ identifier: String) {
        // An item behind a reveal lock isn't named, not even by its app (MB-SEC-056).
        guard !revealGate.isScreened(identifier) else {
            return RebrabHUD.show(symbol: "questionmark.circle", text: "That menu bar item isn’t in the menu bar right now")
        }
        let bundleID = Self.bundleIdentifier(ofItem: identifier)
        let running = bundleID.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        let snapshot = (sectionController as? RebrabSectionController)?.snapshot(for: identifier)
        let name = snapshot.map { MenuBarItemDisplayName.displayName(for: $0, customNames: MenuBarItemDisplayName.customNames()) }
            ?? bundleID.flatMap(Self.applicationName(bundleIdentifier:))
            ?? Self.itemTitle(of: identifier)
        RebrabHUD.show(symbol: "questionmark.circle", text: Self.missingItemMessage(name: name, appIsRunning: running))
    }

    /// The message: an app known not to run is named as not running; otherwise the item isn't in the bar now.
    nonisolated static func missingItemMessage(name: String, appIsRunning: Bool?) -> LocalizedStringResource {
        appIsRunning == false
            ? "\(name) isn’t running, so its menu bar item can’t open"
            : "\(name) isn’t in the menu bar right now"
    }

    /// The bundle identifier an item identifier ("namespace:title") names; nil for one that isn't an app's.
    nonisolated static func bundleIdentifier(ofItem identifier: String) -> String? {
        guard let namespace = identifier.split(separator: ":", maxSplits: 1).first.map(String.init),
              namespace.contains("."), namespace != "com.apple.MenuBarAgent"
        else { return nil }
        return namespace
    }

    /// The item's own title, the part after the namespace.
    nonisolated static func itemTitle(of identifier: String) -> String {
        let parts = identifier.split(separator: ":", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : identifier
    }

    /// The app's name as Finder shows it, when LaunchServices knows the app.
    static func applicationName(bundleIdentifier: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
