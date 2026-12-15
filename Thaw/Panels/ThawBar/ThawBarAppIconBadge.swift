//
//  ThawBarAppIconBadge.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI

/// The owning app's icon, drawn small beside an item in the Rebrab Bar when "Show app icons beside items" is on
/// (MB-SB-017). It comes from the app's icon, never from a capture, and it is decoration: the item keeps its own
/// accessibility label.
enum ThawBarAppIconBadge {
    /// The badge's side, a little under a menu bar glyph's height.
    static let side: CGFloat = 12
    /// The gap between the badge and the item's picture.
    static let spacing: CGFloat = 3

    /// Which process to read the icon from. `requiresBundleMatch` is set when the item names no source process and
    /// the window owner stands in for it: the owner counts only if it is the app the item's namespace names, so a
    /// host process never lends its icon.
    nonisolated struct Source: Equatable {
        let pid: pid_t
        let bundleIdentifier: String?
        let requiresBundleMatch: Bool
    }

    /// Where an item's badge comes from, or nil for an item that gets none: Apple's system items (their host process
    /// isn't the module's app, as the app-icon setting also knows; OverflowFallbackIcon.usesCapturedSystemPreview),
    /// Rebrab's own items and its stand-ins.
    nonisolated static func source(for item: MenuBarItem) -> Source? {
        let tag = item.tag
        guard !tag.isSystemItem, !tag.isNonConcealableSystemItem, !tag.isThawOwnedNamespace, !ThawExtraGlyph.isStandIn(tag)
        else { return nil }
        let bundleIdentifier = tag.namespace.bundleIdentifier
        if let sourcePID = item.sourcePID {
            return Source(pid: sourcePID, bundleIdentifier: bundleIdentifier, requiresBundleMatch: false)
        }
        guard bundleIdentifier != nil else { return nil }
        return Source(pid: item.ownerPID, bundleIdentifier: bundleIdentifier, requiresBundleMatch: true)
    }

    // MARK: Icons

    /// Each process's cache key, its bundle identifier; nil caches "no badge". Read before any NSRunningApplication
    /// is made, since a view body asks on every evaluation (the problem OverflowFallbackIcon.cachedAppIcon describes).
    @MainActor private static var keysByPID: [pid_t: String?] = [:]
    @MainActor private static var iconsByKey: [String: NSImage] = [:]

    /// Prunes the cache whenever the set of running apps changes, from the first lookup on. NSWorkspace's terminate
    /// notification isn't posted for LSUIElement and background apps, which most menu bar apps are, so this watches
    /// the running list itself (RunningApplicationsObserver, #213).
    @MainActor private static let runningApps: RunningApplicationsObserver = {
        let observer = RunningApplicationsObserver { ThawBarAppIconBadge.pruneToRunningApps() }
        observer.start()
        return observer
    }()

    /// The badge's icon for an item, or nil when it gets none.
    @MainActor
    static func icon(for item: MenuBarItem) -> NSImage? {
        guard let source = source(for: item) else { return nil }
        _ = runningApps
        if let known = keysByPID[source.pid] {
            return known.flatMap { iconsByKey[$0] }
        }
        guard let app = NSRunningApplication(processIdentifier: source.pid),
              !source.requiresBundleMatch || app.bundleIdentifier == source.bundleIdentifier
        else {
            keysByPID[source.pid] = .some(nil)
            return nil
        }
        let key = app.bundleIdentifier ?? "pid:\(source.pid)"
        if iconsByKey[key] == nil {
            iconsByKey[key] = app.icon ?? app.bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
        keysByPID[source.pid] = iconsByKey[key] == nil ? .some(nil) : key
        return iconsByKey[key]
    }

    /// Drops the processes that are gone, so the cache stays bounded and a reused pid is looked up again rather than
    /// served the quit app's icon.
    @MainActor
    static func pruneToRunningApps() {
        let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        (keysByPID, iconsByKey) = pruned(keysByPID: keysByPID, iconsByKey: iconsByKey, running: running)
    }

    /// The cache without the processes not in `running`, and without the icons no remaining process maps to.
    nonisolated static func pruned<Icon>(
        keysByPID: [pid_t: String?],
        iconsByKey: [String: Icon],
        running: Set<pid_t>
    ) -> (keysByPID: [pid_t: String?], iconsByKey: [String: Icon]) {
        let keys = keysByPID.filter { running.contains($0.key) }
        let used = Set(keys.values.compactMap(\.self))
        return (keys, iconsByKey.filter { used.contains($0.key) })
    }

    /// The width a badge adds to an item's cell: none while the setting is off or the item gets no badge.
    @MainActor
    static func addedWidth(for item: MenuBarItem, appState: AppState) -> CGFloat {
        guard appState.settings.thawBar.showAppIconsInThawBar, icon(for: item) != nil else { return 0 }
        return side + spacing
    }
}

/// The badge itself: the icon at its own small size, hidden from VoiceOver.
struct ThawBarAppIconBadgeView: View {
    let icon: NSImage

    var body: some View {
        Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: ThawBarAppIconBadge.side, height: ThawBarAppIconBadge.side)
            .accessibilityHidden(true)
    }
}
