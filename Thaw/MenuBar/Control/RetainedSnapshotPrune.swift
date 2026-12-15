//
//  RetainedSnapshotPrune.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel

/// When a retained item snapshot is dropped (ADR 0014, Inventory and identity: "drop an entry after 30 days if its
/// owner app is no longer installed and no saved layout uses it").
///
/// Each retained entry has a last-seen date: when its item was last drawn. An entry is dropped once it hasn't been
/// seen for 30 days, its owner app is no longer installed and no saved profile names it. Only the snapshot goes,
/// which is what lists the item in Layout, search and the secondary bar while it isn't drawn; the item's section
/// in the layout stays, so an app installed again comes back where it was.
nonisolated enum RetainedSnapshotPrune {
    /// The section controller's prune state: when each retained item was last drawn (read from defaults on first
    /// use), whether this launch pruned, and what the prune reads.
    struct State {
        var lastSeen: [String: Date]?
        var hasPruned = false
        /// The skipped prune's log line is written once a launch, not at every look.
        var skipLogged = false
        var inputs = Inputs()
        /// The snapshot store's own state: what it carries, and whether it may save (#460).
        var store = RetainedSnapshotStore.State()
    }

    /// What the prune reads of the Mac: the saved profiles, installed apps and the time.
    struct Inputs {
        /// Every item a saved profile names: their snapshots are kept. Nil when a profile can't be read, which skips
        /// the prune.
        var savedLayoutIdentifiers: @MainActor () -> Set<String>? = { nil }
        var isAppInstalled: @MainActor (String) -> Bool = { RetainedSnapshotPrune.isInstalledOnThisMac($0) }
        var now: @MainActor () -> Date = { Date() }
    }

    static let maximumAge: TimeInterval = 30 * 24 * 60 * 60
    static let lastSeenDefaultsKey = "RebrabRetainedItemLastSeen"
    /// A drawn item's date is written again only once it is this old, so the bar's redraws don't rewrite defaults.
    static let refreshInterval: TimeInterval = 24 * 60 * 60

    /// The last-seen dates after a look at the bar: drawn entries are dated now (at most once a day), an entry with
    /// no date starts its clock now, and dates of entries no longer retained are forgotten. Nil when nothing changed.
    static func lastSeen(
        _ lastSeen: [String: Date],
        retained: Set<String>,
        drawn: Set<String>,
        now: Date
    ) -> [String: Date]? {
        // A date in the future (a clock set back) is taken as now, so it can't keep an entry for ever.
        var next = lastSeen.filter { retained.contains($0.key) }.mapValues { min($0, now) }
        for key in retained {
            guard let seen = next[key] else {
                next[key] = now
                continue
            }
            if drawn.contains(key), now.timeIntervalSince(seen) >= refreshInterval {
                next[key] = now
            }
        }
        return next == lastSeen ? nil : next
    }

    /// The retained entries to drop now.
    /// - Parameters:
    ///   - isInstalled: Whether the app with this bundle identifier is installed. An owner that isn't a bundle
    ///     identifier (some items are keyed by executable name) always counts as installed, so it's never dropped.
    ///   - savedLayoutIdentifiers: Every item a saved profile names.
    static func expired(
        retained: Set<String>,
        lastSeen: [String: Date],
        drawn: Set<String>,
        savedLayoutIdentifiers: Set<String>,
        now: Date,
        isInstalled: (String) -> Bool
    ) -> Set<String> {
        retained.filter { key in
            guard !drawn.contains(key), !savedLayoutIdentifiers.contains(key),
                  let seen = lastSeen[key].map({ min($0, now) }), now.timeIntervalSince(seen) >= maximumAge,
                  let owner = MenuBarItemTag.persistentIdentifierParts(key)?.namespace
            else { return false }
            return looksLikeBundleIdentifier(owner) && !isInstalled(owner)
        }
    }

    static func looksLikeBundleIdentifier(_ owner: String) -> Bool {
        owner.contains(".") && !owner.contains(" ")
    }

    static func load(from defaults: UserDefaults) -> [String: Date] {
        loadIfReadable(from: defaults) ?? [:]
    }

    /// The dates, none when there are none yet, or nil when the stored value isn't a map of dates (#460).
    static func loadIfReadable(from defaults: UserDefaults) -> [String: Date]? {
        guard let stored = defaults.object(forKey: lastSeenDefaultsKey) else { return [:] }
        return stored as? [String: Date]
    }

    static func save(_ lastSeen: [String: Date], to defaults: UserDefaults) {
        defaults.set(lastSeen, forKey: lastSeenDefaultsKey)
    }

    @MainActor
    static func isInstalledOnThisMac(_ bundleIdentifier: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
    }
}
