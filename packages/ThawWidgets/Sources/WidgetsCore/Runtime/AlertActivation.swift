//
//  AlertActivation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Brings the module forward for an alert, and gives the front back to the app that had it once the alert is answered.
/// Left in front, the module would refuse the next shortcut action ("Rebrab Widgets is in front") and its window would
/// stay over what the person was doing. Each step is a closure, so the order is tested without an alert.
@MainActor
struct AlertActivation {
    var ownProcess: pid_t = ProcessInfo.processInfo.processIdentifier
    var frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var activateSelf: () -> Void = { NSApp.activate() }
    var giveBack: (pid_t) -> Void = { _ = NSRunningApplication(processIdentifier: $0)?.activate() }

    /// Runs `show` (a modal alert) with the module in front, then gives the front back to the app that had it.
    func around<Result>(_ show: () -> Result) -> Result {
        let previous = frontmost().flatMap { $0 == ownProcess ? nil : $0 }
        activateSelf()
        let result = show()
        if let previous { giveBack(previous) }
        return result
    }
}
