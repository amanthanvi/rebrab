//
//  NativeVisibilityRecoveryLaunch.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore
import MenuBarModel

@MainActor
enum NativeVisibilityRecoveryLaunch {
    nonisolated static let argument = "--recover-menu-bar-visibility"
    static var isRequested: Bool {
        isRequested(in: ProcessInfo.processInfo.arguments)
    }

    static func isRequested(in arguments: [String]) -> Bool {
        arguments.contains(argument)
    }

    /// One running app, reduced to what the conflict rule reads.
    struct RunningApplication {
        var processIdentifier: pid_t
        var isTerminated: Bool
        var bundleIdentifier: String?
        var localizedName: String?
    }

    private(set) static var isHandingOff = false
    private static let bartenderBundleIdentifier = "com.surteesstudios.Bartender"

    static func conflictingApplications() -> [String] {
        conflictingApplications(
            among: NSWorkspace.shared.runningApplications.map { app in
                RunningApplication(
                    processIdentifier: app.processIdentifier,
                    isTerminated: app.isTerminated,
                    bundleIdentifier: app.bundleIdentifier,
                    localizedName: app.localizedName
                )
            },
            ownProcessIdentifier: ProcessInfo.processInfo.processIdentifier,
            ownBundleIdentifier: Bundle.main.bundleIdentifier
        )
    }

    /// Other live copies of Rebrab, including this build's own bundle, the unsigned test build, Thaw and Bartender.
    static func conflictingApplications(
        among applications: [RunningApplication],
        ownProcessIdentifier: pid_t,
        ownBundleIdentifier: String?
    ) -> [String] {
        applications.compactMap { app in
            guard app.processIdentifier != ownProcessIdentifier, !app.isTerminated,
                  let bundle = app.bundleIdentifier
            else { return nil }
            if let thaw = ConflictingAppDetector.thawName(bundle) {
                return thaw
            }
            guard bundle == bartenderBundleIdentifier
                || bundle == SingleInstanceRule.testBundleIdentifier
                || SingleInstanceRule.isThawApp(bundleIdentifier: bundle, ownBundleIdentifier: ownBundleIdentifier)
            else { return nil }
            return app.localizedName ?? bundle
        }
    }

    /// Recovery may touch the app list only when launched for it and alone.
    static func ensureExclusiveAccess(isRequested: Bool, conflictingApplications: [String]) throws {
        guard isRequested else { throw NativeVisibilityRecoveryModel.RecoveryError.normalLaunch }
        guard conflictingApplications.isEmpty else { throw NativeVisibilityRecoveryModel.RecoveryError.otherManagerRunning }
    }

    /// The app's file name without its extension, or the bundle ID for an app that is not installed.
    static func displayName(forBundleID bundleID: String, applicationURL: URL?) -> String {
        guard let applicationURL else { return bundleID }
        return applicationURL.deletingPathExtension().lastPathComponent
    }

    /// True for the error a record throws when it exists but can't be read. Rebrab's record is MenuBarControl's
    /// journal, which is moved aside when it can't be decoded (quarantined) and left alone when a newer build
    /// wrote it; either way the recovery screen explains it and lists nothing until it is set aside.
    nonisolated static func isUnreadableRecord(_ error: Error) -> Bool {
        switch error as? JournalError {
        case .quarantined, .newerVersion: true
        case nil: false
        }
    }

    /// Keeps a copy of the records before the handoff. A record that can't be
    /// read has nothing to keep, and the recovery screen offers to set it
    /// aside, so the handoff goes ahead and the file stays where it is.
    static func preserveRecordsBeforeHandoff(_ preserve: () throws -> Void) throws {
        do {
            try preserve()
        } catch where isUnreadableRecord(error) {
            return
        }
    }

    /// The journal stays in place across the handoff.
    private static func launchRecoveryWindow() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [argument]
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
    }

    static func openRecovery(
        session: MenuBarControlSession = .shared,
        launch: @MainActor () async throws -> Void = launchRecoveryWindow
    ) async throws {
        guard session.beginExclusiveOperation(.openingRecovery) else {
            throw MaintenanceTools.ToolError.maintenanceOperationInProgress
        }
        do {
            try await launch()
            isHandingOff = true
            ApplicationTermination.request()
        } catch {
            session.endExclusiveOperation(.openingRecovery)
            await session.resumeControl()
            throw error
        }
    }
}

extension NativeVisibilityRecoveryModel {
    /// Recovery over Control Center's app list: it restores the apps Rebrab's own record says it switched off,
    /// and lists the others for System Settings (NativeVisibilityRecoveryModel.rebrabEnvironment).
    static func live() -> NativeVisibilityRecoveryModel {
        NativeVisibilityRecoveryModel(environment: rebrabEnvironment())
    }
}
