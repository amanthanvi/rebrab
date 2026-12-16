//
//  WidgetActionRunner.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation

/// Runs a menu entry's action for the menu bar: through ActionRunner on the real Mac, and says so when
/// it didn't run. What a widget may do is decided by ActionPolicy, here at the moment it runs.
enum WidgetActionRunner {
    @MainActor
    static func run(_ action: WidgetAction, from source: ActionRunner.Source) {
        Task { @MainActor in
            let outcome = await ActionRunner.run(action, in: SystemActionEnvironment.shared, from: source)
            switch outcome {
            case .ran, .cancelled: break
            case let .refused(message), let .failed(message): inform(message)
            }
        }
    }

    /// A short notice that an action didn't run and why.
    @MainActor
    private static func inform(_ message: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "The action didn’t run")
        alert.informativeText = message
        alert.alertStyle = .informational
        AlertActivation().around { _ = alert.runModal() }
    }
}
