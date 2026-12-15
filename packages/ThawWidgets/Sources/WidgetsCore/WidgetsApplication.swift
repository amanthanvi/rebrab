//
//  WidgetsApplication.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import OSLog
import SwiftUI
import ThawModuleKit

/// The Widgets module app. While it runs, the widget icon and the widgets you built are in the
/// menu bar; opening it shows the builders.
public enum WidgetsApplication {
    @MainActor
    public static func run() {
        let app = NSApplication.shared
        let delegate = WidgetsAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

/// Copies the widget design Thaw saved before widgets became a module.
enum WidgetSettingsImport {
    private static let importedKey = "ImportedThawWidgetSettings"

    /// Copies the settings once, the first time the module runs.
    static func importFromThaw(into store: UserDefaults, hostDefaults: UserDefaults?) {
        guard !store.bool(forKey: importedKey) else { return }
        store.set(true, forKey: importedKey)
        guard let host = hostDefaults else { return }
        for (key, value) in host.dictionaryRepresentation() where key.hasPrefix(WidgetKeys.prefix) {
            store.set(value, forKey: key)
        }
    }
}

@MainActor
final class WidgetsAppDelegate: NSObject, NSApplicationDelegate {
    private let window = ModuleWindowController(title: String(localized: "Widgets")) { WidgetsView() }

    private let hostBundleIdentifier = ModuleLaunchEnvironment.hostBundleIdentifier()

    /// Kills every script a widget started when the module is asked to quit by a signal, which skips
    /// applicationWillTerminate and would leave them running.
    private var terminationSignal: DispatchSourceSignal?

    /// Quits the module when the Rebrab that launched it ends, so its items and scripts don't outlive it.
    private var hostWatch: ModuleHostWatch?

    func applicationDidFinishLaunching(_: Notification) {
        terminationSignal = BoundedCommand.stopOnSIGTERM()
        hostWatch = ModuleHostWatch.endWithHost(hostBundleIdentifier: hostBundleIdentifier) {
            // However the host ended, a file that names it goes with the module, so a crash leaves none.
            NowPlayingFeed.shared.hostEnded()
            NSApp.terminate(nil)
        }
        WidgetSettingsImport.importFromThaw(
            into: .standard,
            hostDefaults: hostBundleIdentifier.flatMap(UserDefaults.init(suiteName:))
        )
        followThawVisibility()
        StatusIconWidgetController.shared.start()
        WidgetEngine.shared.start()
        runRequestedAction()
    }

    /// Debug only: runs the one menu entry the launcher asked for with `-RebrabWidgetsRunActionOnStart`, if any.
    /// See LaunchActionRequest for what it may run.
    private func runRequestedAction() {
        #if DEBUG
            guard let request = LaunchActionRequest.request(in: ProcessInfo.processInfo.arguments) else { return }
            let library = DefaultsWidgetStore().load()
            Task { @MainActor in
                await LaunchActionRequest.run(request, in: library, environment: SystemActionEnvironment.shared) { line in
                    Self.runActionLog.info("RunActionOnStart \(line, privacy: .public)")
                }
            }
        #endif
    }

    private static let runActionLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab.module.widgets", category: "RunActionOnStart")

    func applicationWillTerminate(_: Notification) {
        WidgetEngine.shared.stop()
        BoundedCommand.terminateAll()
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showWindow()
        return false
    }

    private func showWindow() {
        window.show()
    }

    /// Hides or shows the icon as Thaw asks, now and on each change it announces.
    private func followThawVisibility() {
        guard let host = hostBundleIdentifier, let bundleID = Bundle.main.bundleIdentifier else { return }
        let apply: @MainActor @Sendable () -> Void = {
            let hidden = WidgetVisibility.isHidden(bundleID, in: WidgetVisibility.folder(host: host))
            StatusItemPublisher.shared.isHiddenByThaw = hidden
            WidgetItemPublisher.shared.isHiddenByThaw = hidden
            WidgetEngine.shared.setHidden(hidden)
        }
        apply()
        DistributedNotificationCenter.default().addObserver(
            forName: WidgetVisibility.notification(host: host), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated(apply)
        }
    }
}
