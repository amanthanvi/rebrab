//
//  SettingsURIHandler+Logging.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3
//

import Foundation

extension SettingsURIRoute {
    /// Allowlisted route token for unified logs; never returns raw host text, URLs, or query strings.
    nonisolated var logToken: String {
        switch self {
        case .set: "set"
        case .toggle: "toggle"
        case .get: "get"
        case .authorize: "authorize"
        case .revealItem: "reveal-item"
        case .releaseItem: "release-item"
        case .revealSection: "reveal-section"
        case .releaseSection: "release-section"
        case .watchSpaces: "watch-spaces"
        case .unwatchSpaces: "unwatch-spaces"
        case .watchNowPlaying: "watch-now-playing"
        case .unwatchNowPlaying: "unwatch-now-playing"
        case let .launcher(operation, _): operation.rawValue
        case .proxyPress: "proxy-press"
        case .toggleThawBar: "toggle-thawbar"
        case .searchPrefilled: "search-prefilled"
        case .dumpItems: "dump-items"
        case let .action(action): action.rawValue
        case .malformed: "malformed"
        case .unrecognized: "unknown"
        }
    }
}

extension SettingsURIHandler {
    private static let allowlistedReadOnlyGetKeys: Set<String> = ["all", "displays", "display", "version"]

    /// Allowlisted settings key token for unified logs; returns "unknown" for unvalidated input.
    static func allowlistedKeyToken(_ key: String) -> String {
        let canonical = canonicalKey(key)
        return isValidSettingsKey(canonical) ? canonical : "unknown"
    }

    /// Allowlisted get-key token for unified logs; returns "missing" or "unknown" for invalid input.
    static func allowlistedGetKeyToken(_ key: String?) -> String {
        guard let key, !key.isEmpty else { return "missing" }
        let canonical = canonicalKey(key)
        if allowlistedReadOnlyGetKeys.contains(canonical) || isValidSettingsKey(canonical) {
            return canonical
        }
        return "unknown"
    }

    /// Typed reason token for `Admission.stop` so logs never echo free-form text or rely on English prefixes.
    nonisolated static func admissionStopLogCode(for code: StopCode) -> String {
        code.rawValue
    }

    /// Allowlisted reason token for `SettingsURIApprovalGate.Refusal`.
    nonisolated static func gateRefusalLogToken(_ refusal: SettingsURIApprovalGate.Refusal) -> String {
        switch refusal {
        case .dialogUp: "dialog-up"
        case .tooSoon: "too-soon"
        case .cooldown: "cooldown"
        case .notConsoleSession: "not-console-session"
        case .interpreter: "interpreter"
        case .impersonation: "impersonation"
        }
    }

    /// State-only token for launcher `move-item` outcomes; never includes item identifiers.
    nonisolated static func moveOutcomeToken(_ outcome: LayoutBatchMoveOutcome) -> String {
        switch outcome {
        case .moved: "moved"
        case .unchanged: "unchanged"
        case .notApplied: "not-applied"
        case .refused: "refused"
        }
    }

    /// State-only token for launcher `activate-item` outcomes.
    nonisolated static func activationOutcomeToken(_ outcome: MenuBarItemActivationOutcome) -> String {
        switch outcome {
        case let .completed(reactionObserved):
            reactionObserved ? "completed-observed" : "completed"
        case .itemUnavailable: "item-unavailable"
        case .identityUnverified: "identity-unverified"
        case .permissionMissing: "permission-missing"
        case .activationFailed: "activation-failed"
        case .zenModeOn: "zen-mode-on"
        }
    }
}
