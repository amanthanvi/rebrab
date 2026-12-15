//
//  FocusWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Intents
import TriggersCore

/// Reads whether a Focus is on. macOS tells an app only that some Focus is on, never which one, and
/// sends no notice when it changes. So the reading is taken again when Rebrab's Focus filter fires, when
/// the Mac wakes and when an app comes to the front, and once a minute while a trigger watches Focus.
@MainActor
final class FocusWatcher {
    private static let recheck: Duration = .seconds(60)
    private var task: Task<Void, Never>?

    static var permission: PermissionState {
        switch INFocusStatusCenter.default.authorizationStatus {
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .unavailable
        default: .notDetermined
        }
    }

    static func requestAccess(then done: @escaping @MainActor () -> Void) {
        INFocusStatusCenter.default.requestAuthorization { _ in
            Task { @MainActor in done() }
        }
    }

    static func read() -> FocusReading {
        guard permission.isGranted, let isFocused = INFocusStatusCenter.default.focusStatus.isFocused else { return .unknown }
        return isFocused ? .on : .off
    }

    func start(onTick: @escaping @MainActor () -> Void) {
        guard task == nil else { return }
        task = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.recheck)
                guard !Task.isCancelled else { return }
                onTick()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
