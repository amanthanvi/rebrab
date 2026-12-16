//
//  MenuBarControlSession+RestoreMenu.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl

extension MenuBarControlSession {
    /// The running manager that blocks Rebrab, offered to quit.
    func conflictingApplications() -> [NSRunningApplication] {
        let own = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications.filter { app in
            !Self.conflictingManagers(
                among: [(app.bundleIdentifier, app.localizedName, app.isTerminated)],
                ownBundleIdentifier: own
            ).isEmpty
        }
    }

    /// The running apps Rebrab must not share the menu bar with, by name.
    nonisolated static func conflictingManagers(
        among running: [(bundleIdentifier: String?, name: String?, isTerminated: Bool)],
        ownBundleIdentifier: String?
    ) -> [String] {
        running.compactMap { app in
            guard !app.isTerminated, let bundle = app.bundleIdentifier else { return nil }
            guard ConflictingAppDetector.sharesMechanism(bundle, ownBundleIdentifier: ownBundleIdentifier) else { return nil }
            return app.name ?? bundle
        }
    }

    nonisolated static let restoreConflict = String(localized: "Quit the other menu bar manager before restoring your layout.")

    static let restoreExplanation = String(
        localized: "Rebrab will undo its visibility changes and restore the order it saved before its first move. This can undo later moves you made yourself."
    )

    nonisolated static func liveCoexistenceCheck(
        coexistenceSignal: MechanismSignal,
        ownBundleID: String
    ) -> @Sendable () -> Bool {
        {
            coexistenceSignal.isRaised || !conflictingManagers(
                among: NSWorkspace.shared.runningApplications.map {
                    (bundleIdentifier: $0.bundleIdentifier, name: $0.localizedName, isTerminated: $0.isTerminated)
                },
                ownBundleIdentifier: ownBundleID
            ).isEmpty
        }
    }
}

extension MenuBarController.RestoreReport {
    /// An entry kept for retry has no write error but still needs attention before uninstalling.
    nonisolated var completionProblems: [String] {
        guard tracked?.keptInJournal.isEmpty == false else { return failures }
        return failures + [String(localized: "Some app visibility settings still need to be restored. Check Allow in Menu Bar in System Settings and try again.")]
    }
}

extension MenuBarControlSession: NSMenuItemValidation {
    func restoreMenuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: String(localized: "Restore Original Layout and Quit…"),
            action: #selector(restoreAndQuitFromMenu),
            keyEquivalent: ""
        )
        item.target = self
        item.isEnabled = canRequestRestore
        return item
    }

    /// AppKit automatically revalidates targeted menu items when their menu opens.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(restoreAndQuitFromMenu) && canRequestRestore
    }

    private var canRequestRestore: Bool {
        activeExclusiveOperation == nil && hasJournaledChanges
    }

    @objc private func restoreAndQuitFromMenu() {
        Task { @MainActor in await requestRestoreFromMenu() }
    }

    func requestRestoreFromMenu() async {
        guard canRequestRestore, confirmRestoreFromMenu(), canRequestRestore else { return }
        await restoreAndQuit()
    }
}
