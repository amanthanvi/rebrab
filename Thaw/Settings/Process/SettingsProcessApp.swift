//
//  SettingsProcessApp.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI

/// `Thaw --settings <pane>`: Settings in a process the app started, with AppState built but never
/// launched. It ends when its last window closes, What's New and Acknowledgements included.
struct SettingsProcessApp: App {
    @NSApplicationDelegateAdaptor private var delegate: SettingsProcessDelegate

    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains(SettingsProcessRoute.launchArgument)
    }

    var body: some Scene {
        WindowActionBridge(registerWindowActions: delegate.appState.registerWindowActions)
        SettingsWindow(appState: delegate.appState)
        WhatsNewWindow(appState: delegate.appState)
        PermissionsWindow(appState: delegate.appState)
        AcknowledgementsWindow(appState: delegate.appState)
    }
}

@MainActor
private final class SettingsProcessDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    private var terminating = false
    private lazy var session = SettingsProcessSession(
        navigationState: appState.navigationState,
        side: SettingsProcessSession.ProcessSide(
            reloadSettings: { [appState] in appState.settings.loadStoredValues() },
            showSettings: { [appState] in
                NSApp.activate()
                appState.openWindow(.settings)
            },
            terminate: { ApplicationTermination.request() },
            showWindow: { [appState] target in
                NSApp.activate()
                appState.openSettingsProcessWindow(target)
            },
            // The hand-over starts from a click in Settings, so its window is the main one.
            settingsFrame: { NSApp.mainWindow?.frame },
            isSettingsShown: { [appState] in appState.navigationState.isSettingsPresented },
            isSimpleMode: { [appState] in appState.settings.general.simpleMode },
            features: SettingsLinkFeatures.child(appState)
        )
    )
    override init() {
        super.init()
        appState.settings.loadStoredValues()
        session.selectLaunchPane(in: ProcessInfo.processInfo.arguments)
        SettingsRemote.current = SettingsRemote(writeLine: { [weak self] in self?.session.writeLine($0) ?? false })
    }

    func applicationWillFinishLaunching(_: Notification) {
        AppDelegate.configureAXMessagingTimeouts()
    }

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.setActivationPolicy(.regular)
        ProcessDisplayName.set(String(localized: "\(Constants.displayName) Settings"))
        NSApp.activate()
        // The app writes to standard input. When it closes, the app has gone, and so does this process.
        session.start(input: .standardInput, output: .standardOutput) { [weak self] in
            if self?.terminating == false { ApplicationTermination.request() }
        }
        appState.settings.privacy.approvalEdits.sessionDidStart()
        if let target = SettingsProcessRoute.launchPane(in: ProcessInfo.processInfo.arguments),
           SettingsProcessRoute.windowTargets.contains(target)
        {
            appState.openSettingsProcessWindow(target)
        } else {
            appState.openWindow(.settings)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        session.willTerminate(hasOpenWindow: NSApp.windows.contains { $0.isVisible && $0.canBecomeMain })
        let reply = UpdateCenter.shared.terminationReply { sender.reply(toApplicationShouldTerminate: true) }
        if reply == .terminateLater {
            session.disconnectForTermination()
            if session.isClosingItself { appState.dismissWindow(.settings) }
        }
        return reply
    }
}
