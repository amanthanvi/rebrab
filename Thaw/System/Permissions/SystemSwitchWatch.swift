//
//  SystemSwitchWatch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Which apps are switched off in System Settings › Menu Bar, for Layout's warning (MB-SEC-023), the
/// Troubleshooting checklist and the settings process. Polls MenuBarAllowState every two seconds while someone
/// listens, so a switch turned off shows within a few. A poll never takes the journal lock (MenuBarAllowState.live).
@MainActor
enum SystemSwitchWatch {
    static let interval = Duration.seconds(2)

    typealias RunningApp = (bundleID: String?, name: String?)

    /// The names of the running apps switched off in System Settings, sorted, each time they change.
    /// Empty while Control Center's list can't be read (no grant).
    static func switchedOffNames(
        reading: @escaping @MainActor () -> Set<String>? = MenuBarAllowState.switchedOffInSystemSettings,
        running: @escaping @MainActor () -> [RunningApp] = runningApps,
        pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: interval) }
    ) -> AsyncStream<[String]> {
        changes(of: { names(switchedOff: reading() ?? [], running: running()) }, pause: pause)
    }

    /// Every app switched off in System Settings, not by Rebrab, now and each time it changes; nil while it
    /// cannot be told.
    static func switchedOff(
        reading: @escaping @MainActor () -> Set<String>? = MenuBarAllowState.switchedOffInSystemSettings,
        pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: interval) }
    ) -> AsyncStream<Set<String>?> {
        changes(of: reading, pause: pause)
    }

    /// value now, and again whenever a poll finds it changed. Polling stops when the listener does.
    static func changes<Value: Equatable & Sendable>(
        of value: @escaping @MainActor () -> Value,
        pause: @escaping @Sendable () async -> Void
    ) -> AsyncStream<Value> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                var last: Value?
                while !Task.isCancelled {
                    let now = value()
                    if last.map({ $0 != now }) ?? true {
                        last = now
                        continuation.yield(now)
                    }
                    await pause()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The running apps among switchedOff, by name, sorted and each once.
    nonisolated static func names(switchedOff: Set<String>, running: [RunningApp]) -> [String] {
        Array(Set(running.compactMap { app in
            app.bundleID.flatMap { switchedOff.contains($0) ? app.name ?? $0 : nil }
        })).sorted()
    }

    static func runningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map { ($0.bundleIdentifier, $0.localizedName) }
    }

    /// System Settings › Menu Bar, where the switches are.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")
}
