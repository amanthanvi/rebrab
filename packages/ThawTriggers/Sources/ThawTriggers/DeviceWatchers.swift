//
//  DeviceWatchers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import SystemConfiguration
import TriggersCore

/// Asks `tmutil status` whether a backup is running. macOS posts no public notice for it, so this is a
/// slow repeat: every 30 seconds, or 15 while a backup runs, and never while the screens sleep. An answer it
/// can't get, or can't read, is reported as unknown, never as no backup.
@MainActor
final class TimeMachineWatcher {
    static let idleInterval: Duration = .seconds(30)
    static let runningInterval: Duration = .seconds(15)
    /// A hung tmutil is stopped, and killed if it won't stop, so it can't end the checks for good.
    static let timeout: TimeInterval = 5

    private var task: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var areScreensAsleep = false

    func start(onChange: @escaping @MainActor (Bool?) -> Void) {
        guard task == nil else { return }
        // The screens may already be asleep, and no notice comes for that.
        areScreensAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.areScreensAsleep = true }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.areScreensAsleep = false }
            },
        ]
        task = Task { @MainActor [weak self] in
            var isRunning = false
            while !Task.isCancelled {
                if self?.areScreensAsleep == false {
                    let output = await ScriptRunner.output(of: ["/usr/bin/tmutil", "status"], timeout: Self.timeout)
                    guard !Task.isCancelled else { return }
                    let reading = output.flatMap(TimeMachineCondition.isBackingUp(statusOutput:))
                    isRunning = reading ?? false
                    onChange(reading)
                }
                try? await Task.sleep(for: isRunning ? Self.runningInterval : Self.idleInterval, tolerance: .seconds(2))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        areScreensAsleep = false
    }
}

/// The width of the screen the menu bar is active on. It is read when an app comes to the front, the Space
/// changes or the displays change, and rechecked every few seconds (not while the screens sleep) because macOS
/// says nothing when another window of the same app, on another screen, takes the keyboard. It reports only a change.
@MainActor
final class ActiveScreenWatcher {
    static let recheckInterval: Duration = .seconds(5)

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var recheck: Task<Void, Never>?

    func start(onChange: @escaping @MainActor () -> Void) {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.didActivateApplicationNotification),
            (workspace, NSWorkspace.activeSpaceDidChangeNotification),
            (.default, NSApplication.didChangeScreenParametersNotification),
        ]
        observers = names.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onChange() }
            })
        }
        recheck = Task { @MainActor in
            var last = Self.readWidth()
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.recheckInterval, tolerance: .seconds(1))
                // Stopped while asleep, or the screens are off: nothing to read.
                guard !Task.isCancelled else { return }
                guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { continue }
                let width = Self.readWidth()
                if width != last {
                    last = width
                    onChange()
                }
            }
        }
    }

    func stop() {
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        recheck?.cancel()
        recheck = nil
    }

    /// Points, or nil when no screen is the main one.
    static func readWidth() -> Double? {
        NSScreen.main.map { Double($0.frame.width) }
    }

    /// Whether a display shows another's picture. The display configuration is public and needs no permission.
    static func readMirroring() -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).contains { CGDisplayIsInMirrorSet($0) != 0 }
    }
}

/// Low Power Mode and heat. Foundation posts a notification for each change.
@MainActor
final class PowerStateWatcher {
    private var observers: [NSObjectProtocol] = []

    func start(onChange: @escaping @MainActor () -> Void) {
        guard observers.isEmpty else { return }
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onChange() }
            })
        }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    static func read() -> (lowPowerMode: Bool, thermal: ThermalReading) {
        let thermal: ThermalReading = switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .nominal
        }
        return (ProcessInfo.processInfo.isLowPowerModeEnabled, thermal)
    }
}

/// Whether a VPN's network interface is up, from the system's network configuration store, which calls back
/// when a network service appears or goes. The VPN's own name is never read.
@MainActor
final class VPNWatcher {
    private var store: SCDynamicStore?
    private var source: CFRunLoopSource?
    private var onChange: (@MainActor () -> Void)?
    private static let patterns = ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Service/[^/]+/IPv6"]

    func start(onChange: @escaping @MainActor () -> Void) {
        guard store == nil else { return }
        self.onChange = onChange
        var context = SCDynamicStoreContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            let watcher = Unmanaged<VPNWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onChange?() }
        }
        guard let created = SCDynamicStoreCreate(nil, "Rebrab Triggers VPN" as CFString, callback, &context),
            SCDynamicStoreSetNotificationKeys(created, nil, Self.patterns as CFArray),
            let runLoopSource = SCDynamicStoreCreateRunLoopSource(nil, created, 0)
        else { return }
        store = created
        source = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    }

    func stop() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        source = nil
        store = nil
        onChange = nil
    }

    /// Whether any network service runs over a tunnel interface. Nil when the store can't be read.
    func read() -> Bool? {
        guard let store else { return nil }
        var tunnelUp = false
        for pattern in Self.patterns {
            guard let keys = SCDynamicStoreCopyKeyList(store, pattern as CFString) as? [String] else { continue }
            for key in keys {
                if let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                   let name = value["InterfaceName"] as? String, VPNCondition.isTunnel(interface: name) {
                    tunnelUp = true
                }
            }
        }
        return tunnelUp
    }
}
