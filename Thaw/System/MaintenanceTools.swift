//
//  MaintenanceTools.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Subprocess
import System

/// Destructive troubleshooting helpers used by Settings → Tools.
///
/// These operate on the current user's Library and TCC entries for Thaw's own
/// bundle identifier and the menu bar's saved positions. They are intentionally
/// narrow: no sudo, and no other apps' preferences.
nonisolated enum MaintenanceTools {
    /// Whether this build offers the layout writes at all: Rebuild Saved Layout and the layout backups, in Tools
    /// and in search. They go through the one writer (LayoutBackups), which refuses and says why without the table
    /// grant; Tools shows their rows only while the app can read the order table.
    static let layoutWritesAreAvailable = true

    /// Quits the menu bar host so launchd starts a fresh one, which clears a
    /// bar stuck in the wrong state. Saved positions are left alone.
    @concurrent
    static func restartMenuBar() async throws {
        try await run(path: "/usr/bin/killall", arguments: [menuBarHostingProcessName])
    }

    /// Process name to killall for the current platform's menu bar host.
    private static var menuBarHostingProcessName: String {
        "MenuBarAgent"
    }

    /// Resets Thaw's Accessibility and Screen Recording decisions and its
    /// picked-file grants, so each is granted again on the next launch.
    @MainActor
    static func resetAppPermissions(
        appState: AppState? = nil,
        defaults: UserDefaults = Defaults.store
    ) async throws -> String {
        try await resetAppPermissions(environment: .live(appState: appState, defaults: defaults))
    }

    @concurrent
    static func run(path: String, arguments: [String]) async throws {
        let result = try await Subprocess.run(
            .path(FilePath(path)),
            arguments: Arguments(arguments),
            output: .string(limit: 64 * 1024),
            error: .string(limit: 64 * 1024)
        )
        let exitStatus = result.terminationStatus.code
        guard result.terminationStatus.isSuccess else {
            let detail = [result.standardOutput, result.standardError]
                .compactMap(\.self)
                .joined(separator: "\n")
            throw ToolError.commandFailed(URL(fileURLWithPath: path).lastPathComponent, exitStatus, detail)
        }
    }
}
