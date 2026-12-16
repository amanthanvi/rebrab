//
//  SettingsLinkVersion.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import OSLog

/// The version of the link between the app and its settings process.
///
/// The host passes `--link-version <n>` after the pane. A settings process runs only against a host that names its own
/// version, because team-signed parent authentication checks the team and not the build: an app that is still running
/// can start the process from a bundle that was replaced under it. Any change to the wire, or to what the two ends
/// hand each other besides messages, bumps `current`. A process that refuses exits `EX_NOPERM`, which the host
/// already answers by showing the pane in the app (`SettingsProcessHost+UnconfirmedTargets.swift`). The host logs that
/// exit as a refused parent authentication, so only this process's `link-version-*` token, in the unified log, tells
/// the two apart.
///
/// A process built before this check ignores the argument, so skew is caught in both directions only between two
/// builds that have it.
nonisolated enum SettingsLinkVersion {
    static let argument = "--link-version"

    /// 1: the check itself (#428 PR 1b). 2: an import's contents go through the handoff directory and never inline (PR 3b).
    /// 3: manual updates, with no updater messages or update preference in onboarding.
    /// 4: saved import IDs, onboarding's Profiles destination, preview readiness, startup choice and its undo revision.
    /// 5: folder sync, incoming profile review, local settings backups, the welcome's Layout destination
    /// and a search row ID when handing a pane to the app.
    /// 6: reviewed settings transfer through the private handoff, host-owned undo and profile display-set bindings.
    static let current = 6

    enum Reason: String, Equatable, Sendable {
        case missing = "link-version-missing"
        case mismatch = "link-version-mismatch"

        /// The reason's fixed name, safe for public logs.
        var logToken: String { rawValue }
    }

    enum Decision: Equatable, Sendable {
        case run
        case refuse(Reason)
    }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab",
        category: "SettingsLinkVersion"
    )

    /// The arguments that name `version`, for the host to pass after the pane.
    static func arguments(version: Int = current) -> [String] {
        [argument, String(version)]
    }

    /// Decides whether this process runs: `.run` only when the first `--link-version` is there and its value is exactly
    /// `ownVersion`, written as `arguments(version:)` writes it. The host's own flag comes before the testing arguments
    /// it forwards, so the first one is the host's.
    static func decide(arguments: [String], ownVersion: Int = current) -> Decision {
        guard let index = arguments.firstIndex(of: argument) else { return .refuse(.missing) }
        guard arguments.indices.contains(index + 1), arguments[index + 1] == String(ownVersion) else {
            return .refuse(.mismatch)
        }
        return .run
    }

    /// Logs why this process won't run, by fixed name.
    static func logRefusal(_ reason: Reason) {
        logger.error("Refusing Settings child launch: \(reason.logToken, privacy: .public)")
    }
}
