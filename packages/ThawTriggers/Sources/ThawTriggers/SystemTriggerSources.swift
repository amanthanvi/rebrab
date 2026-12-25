//
//  SystemTriggerSources.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import ThawModuleKit
import TriggersCore

/// The Mac as the engine's environment. Each source starts only while an enabled trigger needs it and
/// is told about changes by the system: notifications, observers and one timer set for the next time the
/// clock alone changes an answer. The only repeats are a script trigger's own interval, a minute's
/// recheck of Focus and the half-minute look at Time Machine, which macOS gives no change notice for.
@MainActor
final class SystemTriggerSources: TriggerSources {
    var report: (@MainActor (_ change: (inout TriggerEnvironment) -> Void) -> Void)?

    private let power = PowerWatcher()
    private let wifi = WiFiWatcher()
    private let focus = FocusWatcher()
    private lazy var location = makeLocationWatcher()
    private var hasLocationWatcher = false
    private var needs = SourceNeeds()
    private var observers: [NSObjectProtocol] = []
    private var hasObservedDisplays = false
    private var hasObservedApps = false
    /// The running list, watched rather than launch and quit notices: macOS posts those for no app with LSUIElement (most menu
    /// bar apps) and no background app, so an app-running trigger on one never saw it start or quit.
    private var runningAppsObservation: RunningAppList.Observation?
    private let runningApps: RunningAppList
    private var focusObservers: [() -> Void] = []
    private var clockTimer: Timer?
    /// The socket queue can have learned of an EOF or a new Zen epoch before the main actor catches up.
    var maySampleScripts: () -> Bool = { true }
    private var scriptTasks: [String: Task<Void, Never>] = [:]
    private let hostFocusNotifications: [Notification.Name]
    private lazy var devices = DeviceSources(report: { [weak self] change in self?.report?(change) }, spaces: ActiveSpaceWatcher(send: sendToHost))
    private let sendToHost: (URL) -> Void

    /// `sendToHost` sends a rebrab:// request to Rebrab, which asks who sent it. A test supplies its own `runningApps`.
    init(
        hostFocusNotifications: [Notification.Name],
        runningApps: RunningAppList = .shared,
        sendToHost: @escaping (URL) -> Void
    ) {
        self.hostFocusNotifications = hostFocusNotifications
        self.runningApps = runningApps
        self.sendToHost = sendToHost
        installClockObservers()
    }

    private func makeLocationWatcher() -> LocationWatcher {
        hasLocationWatcher = true
        let watcher = LocationWatcher()
        watcher.observeAuthorization { [weak self] state in
            self?.report? { $0.permissions[.location] = state }
            // The Wi-Fi name is withheld until Location is allowed, so it is read again the moment it is.
            if state.isGranted {
                self?.readWiFi()
            }
        }
        return watcher
    }

    // MARK: Permissions

    func refreshPermissions() {
        let location = location.permission
        let focus = FocusWatcher.permission
        let bluetooth = devices.bluetooth.permission
        report? {
            $0.permissions[.location] = location
            $0.permissions[.focus] = focus
            $0.permissions[.bluetooth] = bluetooth
        }
    }

    func requestPermission(_ permission: TriggerPermission) {
        switch permission {
        case .location:
            location.requestAccess()
        case .focus:
            FocusWatcher.requestAccess { [weak self] in
                self?.refreshPermissions()
                self?.readFocus()
            }
        case .bluetooth:
            // Reads and starts watching by itself once macOS has answered, if a trigger needs it.
            devices.bluetooth.requestAccess { [weak self] in self?.refreshPermissions() }
        }
    }

    func currentPlace() async -> (latitude: Double, longitude: Double)? {
        await location.currentFix()
    }

    // MARK: Configuring

    func configure(_ needs: SourceNeeds) {
        let previous = self.needs
        self.needs = needs
        if needs.kinds.contains(.power), !previous.kinds.contains(.power) {
            power.start { [weak self] in self?.readPower() }
            readPower()
        } else if !needs.kinds.contains(.power) {
            power.stop()
        }
        if needs.kinds.contains(.wifi), !previous.kinds.contains(.wifi) {
            wifi.start { [weak self] in self?.readWiFi() }
            readWiFi()
        } else if !needs.kinds.contains(.wifi) {
            wifi.stop()
        }
        configureLocation(wanted: needs.kinds.contains(.location))
        if needs.kinds.contains(.displays) {
            observeDisplays()
        } else {
            report? {
                $0.displays = nil
                $0.isMirroring = nil
            }
        }
        if needs.kinds.contains(.apps) {
            observeApps()
        }
        configureFocus(wanted: needs.kinds.contains(.focus), wasWanted: previous.kinds.contains(.focus))
        configureScripts(needs.scripts)
        devices.configure(needs.kinds)
        armClock(for: needs.nextClockChange)
        if !needs.kinds.contains(.apps) {
            runningAppsObservation = nil
            report? {
                $0.runningApps = nil
                $0.frontmostApp = nil
            }
        }
    }

    private func configureLocation(wanted: Bool) {
        if wanted {
            location.startUpdating { [weak self] reading in
                self?.report? { $0.location = reading }
            }
        } else if hasLocationWatcher {
            location.stopUpdating()
            report? { $0.location = .unknown }
        }
    }

    private func configureFocus(wanted: Bool, wasWanted: Bool) {
        guard wanted != wasWanted else { return }
        if wanted {
            focus.start { [weak self] in self?.readFocus() }
            observeFocusEvents()
            readFocus()
        } else {
            focus.stop()
            focusObservers.forEach { $0() }
            focusObservers = []
            report? { $0.focus = .unknown }
        }
    }

    // MARK: Readings

    private func readPower() {
        let reading = PowerWatcher.read()
        report? { $0.battery = reading }
    }

    private func readWiFi() {
        guard needs.kinds.contains(.wifi) else { return }
        let reading = WiFiWatcher.read()
        report? { $0.wifi = reading }
    }

    private func readFocus() {
        guard needs.kinds.contains(.focus) else { return }
        let reading = FocusWatcher.read()
        // Allowing or withdrawing Focus access in System Settings sends no notice, so it is read here too.
        let permission = FocusWatcher.permission
        report? {
            $0.focus = reading
            $0.permissions[.focus] = permission
        }
    }

    private func readDisplays() {
        guard needs.kinds.contains(.displays) else { return }
        let displays = NSScreen.screens.compactMap { screen -> DisplayReading? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(number.uint32Value)
            return DisplayReading(id: String(id), name: screen.localizedName, isBuiltIn: CGDisplayIsBuiltin(id) != 0)
        }
        let mirroring = ActiveScreenWatcher.readMirroring()
        report? {
            $0.displays = displays
            $0.isMirroring = mirroring
        }
    }

    private func readApps() {
        guard needs.kinds.contains(.apps) else { return }
        let running = Set(runningApps.apps().compactMap(\.bundleIdentifier))
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        report? {
            $0.runningApps = running
            $0.frontmostApp = frontmost
        }
    }

    // MARK: Observers

    private func observeDisplays() {
        // Read every time the source becomes wanted: its readings were cleared when it wasn't.
        defer { readDisplays() }
        guard !hasObservedDisplays else { return }
        hasObservedDisplays = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.readDisplays() }
        })
    }

    private func observeApps() {
        defer { readApps() }
        if runningAppsObservation == nil {
            runningAppsObservation = runningApps.observe { [weak self] in self?.readApps() }
        }
        guard !hasObservedApps else { return }
        hasObservedApps = true
        // The frontmost app changes without the list changing.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.readApps() }
        })
    }

    private func observeFocusEvents() {
        // Rebrab's Focus filter fires as a Focus turns on or off, so the reading is taken at that moment.
        for name in hostFocusNotifications {
            let center = DistributedNotificationCenter.default()
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readFocus() }
            }
            focusObservers.append { center.removeObserver(token) }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didActivateApplicationNotification] {
            let center = NSWorkspace.shared.notificationCenter
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readFocus() }
            }
            focusObservers.append { center.removeObserver(token) }
        }
    }

    // MARK: The clock

    private func installClockObservers() {
        let names: [(NotificationCenter, Notification.Name)] = [
            (.default, .NSSystemClockDidChange), (.default, .NSSystemTimeZoneDidChange), (.default, .NSCalendarDayChanged),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
        ]
        for (center, name) in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // The calendar can change under the engine, so it reads the current one again.
                    self.report? { $0.calendar = .current }
                    self.armClock(for: self.needs.nextClockChange)
                }
            })
        }
    }

    private func armClock(for date: Date?) {
        clockTimer?.invalidate()
        clockTimer = nil
        guard let date else { return }
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The timer can fire a little before the boundary, after a clock change. The engine would
                // then see the same boundary again and never set another, so it is set again for what is left.
                if Date.now < date {
                    self.armClock(for: date)
                }
                self.report? { _ in }
            }
        }
        // A timer left to fire a little late is fine: the engine reads the clock when it does.
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }
}

extension SystemTriggerSources {
    // MARK: Scripts

    private func configureScripts(_ scripts: [ScriptCondition]) {
        let approved = scripts.filter { $0.selection != nil }
        let wanted = Dictionary(approved.map { ($0.readingKey, $0) }, uniquingKeysWith: { first, _ in first })
        for key in Array(scriptTasks.keys) where wanted[key] == nil {
            scriptTasks[key]?.cancel()
            scriptTasks[key] = nil
            report? { $0.scripts[key] = nil }
        }
        for (key, script) in wanted where scriptTasks[key] == nil {
            scriptTasks[key] = Task { @MainActor [weak self] in
                while !Task.isCancelled, self?.maySampleScripts() == true {
                    let reading = await ScriptRunner.run(script)
                    guard !Task.isCancelled, self?.maySampleScripts() == true else { return }
                    self?.report? { $0.scripts[key] = reading }
                    try? await Task.sleep(for: .seconds(script.clampedInterval))
                }
            }
        }
    }
}
