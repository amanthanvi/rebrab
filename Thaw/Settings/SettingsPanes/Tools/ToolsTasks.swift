//
//  ToolsTasks.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Work the Troubleshooting page asks for that only the running app can do. Its settings process
/// sends one over the link, after the person confirmed it there.
nonisolated enum ToolsTask: Codable, Equatable, Sendable {
    case run(MaintenanceToolAction)
    /// Quit Thaw and open the window that restores missing menu bar items.
    case openRecovery
    /// Write a fresh item list beside the logs and say where it is.
    case writeItemList
    /// Put back the layout backup kept at this location, as one explicit edit through the one writer.
    case restoreBackup(URL)
}

/// What a task says while it runs. The last two only cross the link, which can't carry a thrown error.
nonisolated enum ToolsTaskEvent: Codable, Equatable, Sendable {
    /// Text for beside the button, such as what was reset.
    case message(String)
    /// What a restore changed and couldn't put back (LayoutBackups.Outcome).
    case restored(LayoutBackups.Outcome)
    /// Leaf filename of the item list written inside the diagnostic log directory.
    case itemListFileName(String)
    case finished
    case failed(String)
}

/// Does the page's tasks in the running app, which has the menu bar engine. Each step is a
/// closure, so a test runs a task without resetting, restarting or quitting anything.
@MainActor
struct ToolsTaskPerformer {
    var waitForMoves: () async -> Void
    /// Resets every setting and trades a swapped bar back; whether the swap was kept, and why. Throws, saying so, when
    /// Privacy's part of the reset can't be confirmed (`AppSettings.ResetUnconfirmed`), once the trade back is done.
    var resetSettings: () async throws -> SwapBackResult
    /// Returns what it changed and the backup it wrote first; throws, saying why, when it changed nothing.
    var rebuildSavedLayout: () async throws -> LayoutBackups.Outcome
    var forgetStrandedRepairs: () -> Void
    var restartMenuBar: () async throws -> Void
    var resetPermissions: () async throws -> String
    var chooseReducedMode: () -> Void
    var openRecovery: () async throws -> Void
    var writeItemList: () throws -> URL
    var restoreBackup: (URL) async throws -> LayoutBackups.Outcome
    var relaunch: () -> Void
    var quit: () -> Void

    /// Runs task to its end, reporting as it goes, and throws what the task failed with.
    func perform(_ task: ToolsTask, report: (ToolsTaskEvent) -> Void) async throws {
        switch task {
        case let .run(action):
            try await run(action) { report(.message($0)) }
        case .openRecovery:
            try await openRecovery()
        case .writeItemList:
            try report(.itemListFileName(writeItemList().lastPathComponent))
        case let .restoreBackup(backup):
            // Killing the host mid-move strands the move's events.
            await waitForMoves()
            let outcome = try await restoreBackup(backup)
            report(.restored(outcome))
        }
    }

    private func run(_ action: MaintenanceToolAction, say: (String) -> Void) async throws {
        if action == .resetMenuBarLayoutPositions || action == .restartMenuBar {
            // Killing the host mid-move strands the move's events.
            await waitForMoves()
        }
        switch action {
        case .resetSettings:
            let swap = try await resetSettings()
            say(Self.resetText(swap))
        case .resetMenuBarLayoutPositions:
            // Rebrab writes the saved layout to the bar again through the one writer; the table stays.
            let outcome = try await rebuildSavedLayout()
            forgetStrandedRepairs()
            say(LayoutBackups.summary(of: outcome))
        case .restartMenuBar:
            try await restartMenuBar()
            say(String(localized: "The menu bar was restarted. Relaunching…"))
            // Thaw's hiding and positions sessions ended with the old host.
            relaunch()
        case .resetPermissions:
            let message = try await resetPermissions()
            say(message)
            quit()
        case .enterReducedMode:
            chooseReducedMode()
            relaunch()
        }
    }

    /// What Reset Settings says: the settings were reset, and whether a swapped bar was traded back or kept (wringer 01#3).
    static func resetText(_ swap: SwapBackResult) -> String {
        switch swap {
        case .done:
            String(localized: "Settings were reset to defaults.")
        case .keptForLater:
            String(localized: "Settings were reset to defaults. Your swapped sections were kept until layout control runs.")
        case let .refused(reason):
            String(localized: "Settings were reset to defaults, but Rebrab kept the swap because the swapped sections couldn’t be traded back: \(reason).")
        }
    }

    /// The steps as the running app takes them.
    static func live(_ appState: AppState) -> ToolsTaskPerformer {
        ToolsTaskPerformer(
            waitForMoves: { await appState.itemManager.moveActivity.waitUntilIdle() },
            resetSettings: { try await appState.settings.resetAllSettingsTradingSwapBack() },
            rebuildSavedLayout: { try await LayoutBackups.rebuild(appState: appState) },
            forgetStrandedRepairs: { appState.itemManager.forgetStrandedRepairs() },
            restartMenuBar: { try await MaintenanceTools.restartMenuBar() },
            resetPermissions: { try await MaintenanceTools.resetAppPermissions(appState: appState) },
            chooseReducedMode: { ReducedModeController.choose(keepingWithAccessibility: true) },
            openRecovery: { try await NativeVisibilityRecoveryLaunch.openRecovery() },
            writeItemList: { try MaintenanceTools.writeItemList() },
            restoreBackup: { try await LayoutBackups.restore($0, appState: appState) },
            relaunch: { appState.restartSelf() },
            quit: { ApplicationTermination.request() }
        )
    }
}

/// Where the Troubleshooting page's work runs: in this process when Settings is one of the app's
/// windows, or in the app when this is its settings process.
@MainActor
enum ToolsTasks {
    /// Runs task, reporting as it goes, and throws what it failed with. A failure in the app
    /// arrives as its text.
    static func perform(
        _ task: ToolsTask,
        appState: AppState,
        remote: SettingsRemote? = .current,
        local: @MainActor (AppState) -> ToolsTaskPerformer = ToolsTaskPerformer.live,
        report: (ToolsTaskEvent) -> Void = { _ in /* Most tasks say nothing the page shows. */ }
    ) async throws {
        guard let remote else {
            return try await local(appState).perform(task, report: report)
        }
        try await appState.settings.tools.appReport.perform(task, via: remote, report: report)
        if task == .run(.resetSettings) {
            forgetWhatResetCleared(in: appState.settings)
        }
    }

    /// Relaunches Thaw. Asked from the settings process, the app relaunches and that process ends with it.
    static func relaunch(
        _ appState: AppState,
        remote: SettingsRemote? = .current,
        local: (AppState) -> Void = { $0.restartSelf() }
    ) {
        if let remote {
            remote.perform(ToolsLink.relaunch)
        } else {
            local(appState)
        }
    }

    /// After the app reset every setting, the settings process reads the stored values again when
    /// the app's writes reach it. This drops what it keeps only in memory, which that never reads.
    static func forgetWhatResetCleared(in settings: AppSettings, hints: FirstRunHintStore = .shared) {
        settings.general.lastCustomThawIcon = nil
        hints.reset()
    }
}
