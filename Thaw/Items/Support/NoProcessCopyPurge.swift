//
//  NoProcessCopyPurge.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// #282: the no-process copies of an app that quit leave the published cache in the change that shows it quit.
///
/// A no-process copy (an ownerless snapshot, #231, or one a reused PID left, #263) names no process, so `purgeItems(ownedBy:)`
/// can't find it by PID, and it stays published until the next full read: about 1 s after a quit that purged something or
/// touched a tracked app, otherwise the 3 s tick. Every list is kept to what publication published, so until then Layout and
/// Search list it, and a drag or a batch move would write that app's key.
///
/// Decided from what the change itself says and the latest pass's read of the running apps. Neither is a new read.
nonisolated enum NoProcessCopyPurge {
    /// The bundles whose no-process copies leave with this change. A bundle leaves only when all of these hold:
    /// - a process of it quit in this change (`quit`);
    /// - no process of it started in this change (`launchedBundles`): a relaunch keeps its copy, which a relaunched app may
    ///   need (#231);
    /// - the latest pass's read (`latest`) lists no process of it other than the ones quitting in this change, so another
    ///   copy of the app that runs keeps it.
    ///
    /// No read yet, no bundle identifier, or any doubt means nothing leaves; the tick handles it.
    static func departedBundles(
        quit: [(pid: pid_t, bundleIdentifier: String?)],
        launchedBundles: Set<String>,
        latest: RunningApplicationSnapshot?
    ) -> Set<String> {
        guard let latest else { return [] }
        let quitting = Set(quit.map { $0.pid })
        return Set(quit.compactMap { process in
            guard let bundle = process.bundleIdentifier,
                  !launchedBundles.contains(bundle),
                  latest.processIDs(ofBundle: bundle).allSatisfy(quitting.contains)
            else { return nil }
            return bundle
        })
    }

    /// The cache without the no-process copies of bundles' apps. A host's namespace (`isSystemItem`: MenuBarAgent, Control
    /// Center and the other Apple hosts, and Rebrab's own) is never matched.
    static func removing(bundles: Set<String>, from cache: MenuBarItemCache, keeping identifiers: Set<String> = []) -> MenuBarItemCache {
        guard !bundles.isEmpty else { return cache }
        var result = cache
        for section in MenuBarSectionName.allCases {
            let kept = result[section].filter { item in
                guard RebrabSectionController.isOwnerless(item), !item.tag.isSystemItem,
                      let bundle = item.tag.namespace.bundleIdentifier
                else { return true }
                return !bundles.contains(bundle) || identifiers.contains(item.canonicalIdentifier)
            }
            // A section nothing left stays as it is: assigning it would add an empty entry the cache's equality sees.
            if kept.count != result[section].count { result[section] = kept }
        }
        return result
    }
}
