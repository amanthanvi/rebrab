//
//  RunningApplicationsObserver.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Calls back on the main actor whenever the set of running applications
/// changes, through key-value observation of NSWorkspace.runningApplications.
///
/// NSWorkspace's launch and terminate notifications are not posted for
/// LSUIElement and background apps, which most menu bar apps are (Rebrab
/// included), so they would miss a hidden login item, a visible menu bar app,
/// or another manager starting or quitting. KVO sees every app.
@MainActor
final class RunningApplicationsObserver {
    private var observation: NSKeyValueObservation?
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    var isObserving: Bool {
        observation != nil
    }

    func start() {
        guard observation == nil else { return }
        observation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.onChange() }
        }
    }

    func stop() {
        observation?.invalidate()
        observation = nil
    }
}
