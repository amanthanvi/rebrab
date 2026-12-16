//
//  MenuBarItemCache+Liveness.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarModel

extension MenuBarItemCache {
    /// Removes departed owners after rebucketing has restored concealed
    /// snapshots, the resurrection path purgeItems(ownedBy:bundleIdentifier:) cannot
    /// see: the purge runs when the owner exits, while rebucketing
    /// resurrects the snapshot on every later cache pass.
    func retainingRunningOwners(
        processIDs: Set<pid_t>,
        bundleIdentifiers: Set<String>,
        withdrawnAppleItems: Set<String> = []
    ) -> Self {
        var cache = self
        for section in MenuBarSectionName.allCases {
            cache[section] = cache[section].filter { item in
                let livenessPID = item.sourcePID ?? item.ownerPID
                if livenessPID > 0 {
                    // A relaunch has a new PID; its old snapshot must not stand
                    // in for the new process's still-unobserved status item.
                    return processIDs.contains(livenessPID)
                }
                // Switching off a system extra can terminate the extra's process. Keep its
                // ownerless tile only while this exact switch is confirmed off by Rebrab.
                if RebrabSectionController.isOwnerless(item), withdrawnAppleItems.contains(item.canonicalIdentifier) {
                    return true
                }
                // Persisted conceal snapshots deliberately have no PID. Keep
                // those only while their publishing bundle is actually running.
                guard let bundleIdentifier = item.tag.namespace.bundleIdentifier else {
                    return false
                }
                return bundleIdentifiers.contains(bundleIdentifier)
            }
        }
        return cache
    }

    /// The cache rebucketed by hider, then kept to the items whose owners run, both judged by running, the pass's one read of
    /// the running apps (#263). The controller takes it first (`RebrabSectionController.noteRunning`), so a retained
    /// snapshot's PID is checked against the same read the liveness filter uses.
    @MainActor
    func rebucketedLive(
        backend: any MenuBarBackend = MenuBarBackendProvider.current,
        hider: (any HidingStateProviding)?,
        allowsAlwaysHidden: Bool,
        running: RunningApplicationSnapshot
    ) -> Self {
        (hider as? RebrabSectionController)?.noteRunning(running)
        // The walked items, before retained snapshots join them: what the stand-in merge's proof counts (#296).
        (hider as? RebrabSectionController)?.noteWalked(managedItems)
        (hider as? RebrabSectionController)?.noteAppleWalk(managedItems)
        // #309: no snapshot for an untitled key no item wears; a walked item wearing it again is listed as itself.
        let withheld = (hider?.withheldFromPublication ?? []).subtracting(managedItems.map(\.canonicalIdentifier))
        return backend.rebucket(self, hider: hider, allowsAlwaysHidden: allowsAlwaysHidden)
            .withholding(withheld)
            .retainingRunningOwners(
                processIDs: running.processIDs,
                bundleIdentifiers: running.bundleIdentifiers,
                withdrawnAppleItems: (hider as? RebrabSectionController)?.withdrawnAppleIdentifiers ?? []
            )
    }

    /// The processes retainingRunningOwners(processIDs:bundleIdentifiers:) checks by PID.
    var livenessPIDs: Set<pid_t> {
        var pids = Set<pid_t>()
        for section in MenuBarSectionName.allCases {
            for item in self[section] {
                let pid = item.sourcePID ?? item.ownerPID
                if pid > 0 {
                    pids.insert(pid)
                }
            }
        }
        return pids
    }

    /// Fresh items plus the cached ones a partial AX walk missed whose apps still run. macOS 27.2
    /// can leave out Thaw's own AXExtrasMenuBar while every other app answers. An ownerless snapshot (#231) isn't carried
    /// over: merged in, it would read as walked, and the next publication would keep it without its conditions.
    static func mergingLiveCachedItems(
        snapshotItems: [MenuBarItem],
        previousCachedItems: [MenuBarItem],
        processIDs: Set<pid_t>,
        bundleIdentifiers: Set<String>
    ) -> [MenuBarItem] {
        var previousCache = MenuBarItemCache(displayID: nil)
        previousCache[.visible] = previousCachedItems.filter { !RebrabSectionController.isOwnerless($0) }
        let liveCachedItems = previousCache.retainingRunningOwners(
            processIDs: processIDs,
            bundleIdentifiers: bundleIdentifiers
        ).managedItems
        return MenuBarItemCache.merging(snapshotItems, withCachedItems: liveCachedItems)
    }
}
