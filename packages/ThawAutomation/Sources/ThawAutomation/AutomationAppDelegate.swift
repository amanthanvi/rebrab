//
//  AutomationAppDelegate.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import AutomationCore
import SwiftUI
import ThawModuleKit

/// Listens for Rebrab's authenticated profile switches over the local host socket and runs the user's scripts.
/// Rebrab launches it in the background; opening it shows the Scripts window.
@MainActor
final class AutomationAppDelegate: NSObject, NSApplicationDelegate {
    private let store = HookStore(defaults: .standard)
    private let catalog = ProfileCatalog.thaw
    private var eventBridge: ScriptsHostEventBridge?
    private lazy var window = ModuleWindowController(title: String(localized: "Scripts")) { [store, catalog] in
        ScriptsView(store: store, catalog: catalog)
    }

    private let hostBundleIdentifier = ModuleLaunchEnvironment.hostBundleIdentifier()

    /// Quits the module when the Rebrab that launched it ends, however it ends.
    private var hostWatch: ModuleHostWatch?

    func applicationDidFinishLaunching(_: Notification) {
        hostWatch = ModuleHostWatch.endWithHost(hostBundleIdentifier: hostBundleIdentifier) { NSApp.terminate(nil) }
        store.importFromThaw(hostDefaults: hostBundleIdentifier.flatMap(UserDefaults.init(suiteName:)), catalog: catalog)
        let store = store
        let runner = ProfileSwitchRunner(
            configuration: { store.configuration },
            run: { hook, context in await HookRunner.runIfEnabled(hook, context: context) }
        )
        _ = startHostEventChannel(runner: runner, hostBundleIdentifier: hostBundleIdentifier)
    }

    @discardableResult
    func startHostEventChannel(
        runner: ProfileSwitchRunner,
        hostBundleIdentifier: String?,
        clientConfiguration: ModuleEventClient.Configuration? = nil,
        onWillApply: (@MainActor () -> Void)? = nil,
        onHostQuitting: (@MainActor () -> Void)? = nil
    ) -> ScriptsHostEventBridge {
        let store = store
        let catalog = catalog
        let bridge = ScriptsHostEventBridge(
            runner: runner,
            onWillApply: onWillApply ?? {
                // A profile imported since launch may carry scripts of its own.
                store.importFromThaw(hostDefaults: nil, catalog: catalog)
            },
            onHostQuitting: onHostQuitting ?? {
                if ModuleHostAddress.hostProcessIdentifier() != nil {
                    NSApp.terminate(nil)
                }
            }
        )
        eventBridge = bridge
        if let clientConfiguration {
            bridge.start(configuration: clientConfiguration)
        } else if let host = hostBundleIdentifier {
            bridge.start(configuration: ModuleEventClient.Configuration(role: .scripts, hostBundleIdentifier: host))
        }
        return bridge
    }

    func tearDownForTesting() {
        eventBridge?.stop()
        eventBridge = nil
    }

    func applicationWillTerminate(_: Notification) {
        eventBridge?.stop()
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showWindow()
        return false
    }

    private func showWindow() {
        window.show()
    }
}
