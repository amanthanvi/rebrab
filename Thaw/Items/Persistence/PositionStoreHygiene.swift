//
//  PositionStoreHygiene.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarModel

/// MenuBarAgent never removes preferred-position keys; stale weights interfere with interpolation.
/// Prune only uninstalled owners, not stopped apps, to preserve user-arranged positions.
@MainActor
enum PositionStoreHygiene {
    private static let diagLog = DiagLog(category: "PositionStoreHygiene")

    /// Keys seen dead on a previous pass, awaiting a second opinion.
    private static let candidatesKey = "MenuBarItemManager.positionStoreHygieneCandidates"

    /// The live store requires macOS 27, but the pruning rules can be tested independently.
    static func pruneCurrentStore(
        permit: borrowing StoreWritePermit,
        store: PermittedPositionStore = MenuBarPositionStoreProvider.current,
        defaults: UserDefaults = .standard
    ) {
        prune(positions: store.readPositions(), defaults: defaults, removing: { doomed in
            // Deleted explicitly: leaving a key out of a write never removes it (ADR 0014, Writer).
            store.removePositions(doomed, permit: permit)
        })
    }

    /// Requires two launches to confirm absence because updates, unmounted volumes and Launch Services delays can hide installed apps.
    /// Calls remove only for a nonempty set and returns those keys sorted.
    @discardableResult
    static func prune(
        positions: [String: Int],
        defaults: UserDefaults = .standard,
        liveOwners: Set<String>? = nil,
        isInstalled: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
        remove: (Set<String>) -> Void
    ) -> [String] {
        prune(positions: positions, defaults: defaults, liveOwners: liveOwners, isInstalled: isInstalled, removing: { doomed in
            remove(doomed)
            return Array(doomed)
        })
    }

    /// The same, with removing saying which keys it removed. A doomed key it didn't remove (the writer held back, as
    /// while the menu bar is auto-hidden) stays a candidate, so the next launch removes it without starting over.
    @discardableResult
    static func prune(
        positions: [String: Int],
        defaults: UserDefaults = .standard,
        liveOwners: Set<String>? = nil,
        isInstalled: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
        removing: (Set<String>) -> [String]
    ) -> [String] {
        let previousCandidates = Set(defaults.stringArray(forKey: candidatesKey) ?? [])
        let liveOwners = liveOwners ?? currentOwnerNames()
        let candidates = Set(positions.keys.filter { isDead($0, liveOwners: liveOwners, isInstalled: isInstalled) })

        // A misspelled pinned-module key names nothing the agent sorts, so it needs no second opinion.
        let misspelled = positions.keys.filter(isMisspelledPinnedModuleKey)
        let doomed = candidates.intersection(previousCandidates).union(misspelled)

        guard !doomed.isEmpty else {
            defaults.set(Array(candidates).sorted(), forKey: candidatesKey)
            if !candidates.isEmpty {
                diagLog.info("hygiene: \(candidates.count) key(s) newly unowned; deferring to next launch")
            }
            return []
        }

        let removed = Set(removing(doomed)).intersection(doomed).sorted()
        defaults.set(Array(candidates.subtracting(removed)).sorted(), forKey: candidatesKey)
        if removed.count < doomed.count {
            diagLog.info("hygiene: \(doomed.count - removed.count) doomed key(s) not removed now; kept for the next launch")
        }
        diagLog.info("hygiene: pruned \(removed.count) of \(positions.count) key(s): \(removed)")
        return removed
    }

    /// Status keys may use bundle IDs or display/process names, such as iStatMenusMenubar.
    /// Collect all forms so bundle lookup failures do not mark running owners as dead.
    private static func currentOwnerNames() -> Set<String> {
        var names = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let bundleID = app.bundleIdentifier {
                names.insert(bundleID)
            }
            if let localized = app.localizedName {
                names.insert(localized)
            }
            if let executable = app.executableURL?.lastPathComponent {
                names.insert(executable)
            }
        }
        return names
    }

    /// Whether key spells a pinned Control Center module by its accessibility title.
    /// The agent sorts Home under module:BentoBox-1; an older build wrote the title form, which nothing reads.
    static nonisolated func isMisspelledPinnedModuleKey(_ key: String) -> Bool {
        guard let name = SystemMenuBarModuleCatalog.pinnedModuleName(inTitle: key) else { return false }
        return key.hasSuffix("com.apple.menuextra.controlcenter-\(name)")
    }

    private static func isDead(_ key: String, liveOwners: Set<String>, isInstalled: (String) -> Bool) -> Bool {
        // Never prune module keys: a disabled Apple module's weight is indistinguishable from an idle one's.
        guard let parsed = MenuBarPositionStoreProvider.current.parseStatusKey(key) else {
            return false
        }
        let owner = parsed.owner

        // Apple's own items come and go with OS features rather than with
        // anything installed, and Thaw's keys are rewritten by Thaw itself.
        guard !SharedConstants.isAppleBundleIdentifier(owner),
              !owner.hasPrefix("com.amanthanvi.rebrab")
        else {
            return false
        }

        if liveOwners.contains(owner) {
            return false
        }

        // Dotless owners are display names; bundle lookup always fails for them and cannot prove absence.
        guard owner.contains(".") else {
            return false
        }

        // Preserve installed apps' positions for their next launch.
        if isInstalled(owner) {
            return false
        }

        return true
    }
}
