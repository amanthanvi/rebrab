//
//  MenuBarItemTag+TitleRules.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//  Modifications copyright (C) 2026 Rebrab contributors

import Foundation
import Synchronization

extension MenuBarItemTag {
    /// Direct-download iStat Menus ID; canonicalIStatMetricTitle prevents live values from churning layout keys.
    /// Prefer hasDynamicMetricTitles(_:) because the app ships under multiple bundle IDs.
    public static let iStatMenusStatusBundleID = "com.bjango.istatmenus.status"

    /// Live metric titles need stable identities; prefix/suffix matching covers multiple builds, including iStat Menus Setapp.
    /// - Important: Add only apps with live values; digit replacement would collapse ordinal titles such as "Fan 1" and "Fan 2".
    private static let dynamicMetricTitleBundleMatchers: [(prefix: String, suffix: String)] = [
        (prefix: "com.bjango.istatmenus", suffix: ".status"),
        (prefix: "eu.exelban.Stats", suffix: ""),
        // OpenUsage service names contain letters, so neutralizing quota digits keeps items distinct.
        (prefix: "com.robinebers.openusage", suffix: ""),
        // Macs Fan Control's temperature titles map to "#°C" so saved order matches and boundary repair can proceed.
        (prefix: "com.crystalidea.macsfancontrol", suffix: ""),
    ]

    /// Whether bundleID belongs to an app whose status-item titles carry live
    /// metric values and therefore need canonicalizing before use as identity.
    public static func hasDynamicMetricTitles(_ bundleID: String) -> Bool {
        dynamicMetricTitleBundleMatchers.contains { matcher in
            bundleID.hasPrefix(matcher.prefix) && bundleID.hasSuffix(matcher.suffix)
        }
    }

    /// Outlook's countdown prefix churns identity, triggering new-item moves and preventing image-cache backoff.
    /// Keep the meeting name after ": "; canonicalIStatMetricTitle would keep the volatile countdown instead.
    private static let countdownPrefixTitleBundleMatchers: [(prefix: String, suffix: String)] = [
        (prefix: "com.microsoft.Outlook", suffix: ""),
    ]

    /// Whether bundleID belongs to an app whose status-item titles lead with a
    /// live countdown and therefore need canonicalizing before use as identity.
    public static func hasCountdownPrefixTitles(_ bundleID: String) -> Bool {
        countdownPrefixTitleBundleMatchers.contains { matcher in
            bundleID.hasPrefix(matcher.prefix) && bundleID.hasSuffix(matcher.suffix)
        }
    }

    /// Wholly volatile titles, such as Dato's date and event countdown, have no stable fragment; use sibling position instead.
    /// - Important: Add only apps with volatile titles in every item; instanceIndex alone distinguishes siblings, so reordering swaps identities.
    private static let volatileTitleBundleMatchers: [(prefix: String, suffix: String)] = singleItemCalendarBundleMatchers + [
        (prefix: "com.sindresorhus.Dato", suffix: ""),
        // ThermalForge's single temperature item uses instanceIndex to avoid migration shuffles.
        // Its startup "Item-0" fallback maps to the same placeholder, preserving identity across launch.
        (prefix: "com.thermalforge.app", suffix: ""),
        // MacThrottle's single status item displays a live temperature.
        (prefix: "com.macthrottle.app", suffix: ""),
        // WeChat's single status item shows its unread count as the whole title.
        (prefix: "com.tencent.xinWeChat", suffix: ""),
        // QQ's single status item shows either Item-0 or an unread badge such as 99+.
        (prefix: "com.tencent.qq", suffix: ""),
    ]

    /// Whether bundleID belongs to an app whose status-item titles are live
    /// text end to end and therefore cannot serve as identity at all.
    public static func hasVolatileTitles(_ bundleID: String) -> Bool {
        isVolatileByDefault(bundleID) || learnedVolatileTitleBundleIDs.withLock { $0.contains(bundleID) }
    }

    private static func isVolatileByDefault(_ bundleID: String) -> Bool {
        // Amphetamine's single item alternates between Item-0, ∞ and 𝗧.
        bundleID == "com.if.Amphetamine" || volatileTitleBundleMatchers.contains { matcher in
            bundleID.hasPrefix(matcher.prefix) && bundleID.hasSuffix(matcher.suffix)
        }
    }

    /// Learn retitling only for single-item owners, such as WeChat's unread count, where collapsing titles cannot confuse siblings.
    /// The AX provider reads off the main actor, so access is locked.
    private static let learnedVolatileTitleBundleIDs = Mutex<Set<String>>([])

    /// The learned owners, for persisting.
    public static var learnedVolatileTitleOwners: Set<String> {
        learnedVolatileTitleBundleIDs.withLock { $0 }
    }

    /// Replaces the learned owners, from persisted state at launch.
    public static func restoreLearnedVolatileTitleOwners(_ bundleIDs: Set<String>) {
        learnedVolatileTitleBundleIDs.withLock { $0 = bundleIDs }
    }

    /// Records bundleID as retitling its item. Returns false when it was
    /// already learned or another rule already canonicalizes its titles.
    @discardableResult
    public static func learnVolatileTitleOwner(_ bundleID: String) -> Bool {
        guard titleCanonicalizer(for: bundleID) == nil else { return false }
        return learnedVolatileTitleBundleIDs.withLock { $0.insert(bundleID).inserted }
    }

    /// Avoid Item-<n> so volatile titles do not enter generic-title reveal matching for unnamed items.
    public static let volatileTitlePlaceholder = "Item"

    /// Discards a wholly volatile title, leaving instanceIndex to
    /// distinguish the app's items from one another.
    public static func canonicalVolatileTitle(_: String) -> String {
        volatileTitlePlaceholder
    }

    /// OneDrive's first line ("OneDrive — Personal") identifies the account and matches the host's position key; only the sync-status line churns.
    /// Keep the account line so multiple accounts retain distinct identities when reordered.
    private static let multilineStatusTitleBundleMatchers: [(prefix: String, suffix: String)] = [
        (prefix: "com.microsoft.OneDrive", suffix: ""),
    ]

    /// Whether bundleID belongs to an app whose status-item titles carry live
    /// status on a line below a stable first line.
    public static func hasMultilineStatusTitles(_ bundleID: String) -> Bool {
        multilineStatusTitleBundleMatchers.contains { matcher in
            bundleID.hasPrefix(matcher.prefix) && bundleID.hasSuffix(matcher.suffix)
        }
    }

    /// Keeps the stable first line, falling back to the raw title if it starts with a newline to avoid empty identities.
    public static func canonicalFirstLineTitle(_ raw: String) -> String {
        guard let firstLine = raw.split(
            separator: "\n",
            maxSplits: 1,
            omittingEmptySubsequences: false
        ).first else {
            return raw
        }
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? raw : trimmed
    }

    /// Shares the registry with identity-building callers; AX must canonicalize before assigning instance indices.
    public static func hasCanonicalizableTitles(_ bundleID: String) -> Bool {
        titleCanonicalizer(for: bundleID) != nil
    }

    /// Only cache the built-in rule. The AX walk can learn a new owner, or
    /// restore a different set, while Layout is open. A learned title takes
    /// precedence over the first-line rule but never over a metric or countdown.
    static func titleCanonicalizer(for bundleID: String) -> ((String) -> String)? {
        let rule = builtInRule(for: bundleID)
        switch rule {
        case .metric: return canonicalIStatMetricTitle
        case .countdown: return canonicalCountdownPrefixTitle
        case .volatile: return canonicalVolatileTitle
        case .multiline, .literal:
            if learnedVolatileTitleBundleIDs.withLock({ $0.contains(bundleID) }) {
                return canonicalVolatileTitle
            }
            if rule == .multiline { return canonicalFirstLineTitle }
            return nil
        }
    }

    private enum TitleRule: Sendable {
        case metric, countdown, volatile, multiline, literal
    }

    private static let builtInRules = Mutex<[String: TitleRule]>([:])

    private static func builtInRule(for bundleID: String) -> TitleRule {
        if let known = builtInRules.withLock({ $0[bundleID] }) { return known }
        let rule: TitleRule = if hasDynamicMetricTitles(bundleID) {
            .metric
        } else if hasCountdownPrefixTitles(bundleID) {
            .countdown
        } else if isVolatileByDefault(bundleID) {
            .volatile
        } else if hasMultilineStatusTitles(bundleID) {
            .multiline
        } else {
            .literal
        }
        // Imported identifiers may be arbitrary strings. Bound both their size
        // and their count. Never retain a title or a live status value here.
        if bundleID.utf8.count <= 255 {
            builtInRules.withLock {
                if $0.count >= 512 { $0.removeAll(keepingCapacity: true) }
                $0[bundleID] = rule
            }
        }
        return rule
    }
}
