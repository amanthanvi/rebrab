//
//  RunningApplicationsObserver.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ThawModuleKit

/// Calls back on the main actor whenever the set of running applications
/// changes. RunningAppList tells all observers of a change in one go, so a
/// callback that reads RunningAppList.shared shares one reading with the others.
///
/// NSWorkspace's launch and terminate notifications are not posted for
/// LSUIElement and background apps, which most menu bar apps are (Rebrab
/// included), so they would miss a hidden login item, a visible menu bar app,
/// or another manager starting or quitting. The running list has every app.
@MainActor
final class RunningApplicationsObserver {
    private var observation: RunningAppList.Observation?
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    var isObserving: Bool {
        observation != nil
    }

    func start() {
        guard observation == nil else { return }
        observation = RunningAppList.shared.observe { [weak self] in self?.onChange() }
    }

    func stop() {
        observation?.stop()
        observation = nil
    }
}
