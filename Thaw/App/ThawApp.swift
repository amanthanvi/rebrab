//
//  ThawApp.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Darwin
import MenuBarModel
import SwiftUI
import ThawCapture

@main
@MainActor
enum ThawEntryPoint {
    static func main() {
        // Before anything could capture: AppState's permission checks start as the delegate is made.
        if TestingLaunchOptions.refusesItemCapture {
            CaptureRefusal.turnOn()
        }
        if RestoreFlag.isRequested {
            RestoreFlag.run()
        }
        if NativeVisibilityRecoveryLaunch.isRequested {
            NativeVisibilityRecoveryApp.main()
        } else if MemoryBench.isRequested {
            MemoryBench.run()
        } else if SettingsProcessApp.isRequested {
            guard let hostPID = SettingsProcessParentAuth.verifyLiveParent() else {
                exit(EX_NOPERM)
            }
            // A host that names another version of the link, or none, is refused as an unauthenticated one is.
            if case let .refuse(reason) = SettingsLinkVersion.decide(arguments: ProcessInfo.processInfo.arguments) {
                SettingsLinkVersion.logRefusal(reason)
                exit(EX_NOPERM)
            }
            SettingsProcessParentAuth.authenticatedHostPID = hostPID
            // The directory an import's contents go through, opened once, never made here (#428).
            ProfilesLink.currentHandoff = SettingsLinkHandoffs.childDirectory(arguments: ProcessInfo.processInfo.arguments, hostPID: hostPID)
            // Configure TipKit only after parent authentication succeeds.
            FeatureTips.configureAtLaunch()
            SettingsProcessApp.main()
        } else {
            // Both the app and the Settings process configure TipKit here, before any scene or default changes.
            FeatureTips.configureAtLaunch()
            // NSApp must be created as the subclass before SwiftUI first asks for it.
            _ = AppProcessApplication.shared
            // Before the first status item exists, or macOS seats Thaw's items with its own spacing.
            OwnStatusItemSpacing.install()
            ResidentBench.startAfterLaunchIfRequested()
            switch AppScenes.choice(environment: ProcessInfo.processInfo.environment) {
            case .full:
                AppScenes.launched = .full
                ThawApp.main()
            case .withoutStatusItemScene:
                AppScenes.launched = .withoutStatusItemScene
                PreviewRunApp.main()
            }
        }
    }
}

/// Which of the app's scene sets this process runs.
enum AppScenes: Equatable {
    /// The app's windows and `WindowActionBridge`, whose `MenuBarExtra` makes a status item in the
    /// process even though it is never inserted.
    case full
    /// The windows alone. A preview run (`PreviewRun`) skips the app's setup and so never opens a window
    /// through the bridge; leaving it out keeps the run from making any status item (#215).
    case withoutStatusItemScene

    static func choice(environment: [String: String]) -> AppScenes {
        PreviewRun.isActive(environment: environment) ? .withoutStatusItemScene : .full
    }

    /// The set the entry point launched in this process; nil before it does, or in another kind of launch.
    @MainActor static var launched: AppScenes?
}

struct ThawApp: App {
    init() {
        Self.configureProbeLogging()
    }

    @NSApplicationDelegateAdaptor var appDelegate: AppDelegate

    var body: some Scene {
        WindowActionBridge(registerWindowActions: appDelegate.appState.registerWindowActions)
        AppWindows(appState: appDelegate.appState)
    }

    static func configureProbeLogging() {
        ScreenCapture.setProbeLoggingEnabled {
            Defaults.bool(forKey: .diagnosticRestrictionSceneProbes)
        }
    }
}

/// `ThawApp` without `WindowActionBridge`, for a preview run (`AppScenes.withoutStatusItemScene`).
struct PreviewRunApp: App {
    init() {
        ThawApp.configureProbeLogging()
    }

    @NSApplicationDelegateAdaptor var appDelegate: AppDelegate

    var body: some Scene {
        AppWindows(appState: appDelegate.appState)
    }
}

/// The app's windows, the same in both scene sets.
struct AppWindows: Scene {
    let appState: AppState

    var body: some Scene {
        SettingsWindow(appState: appState)
        PermissionsWindow(appState: appState)
        WhatsNewWindow(appState: appState)
        AcknowledgementsWindow(appState: appState)
    }
}
