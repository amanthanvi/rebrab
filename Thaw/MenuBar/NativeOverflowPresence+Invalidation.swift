//
//  NativeOverflowPresence+Invalidation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel

/// What a display change or an engine reset does to the answers (MB-SB-011): they read "can't tell" until the engine answers
/// from evidence taken after it, so the Rebrab Bar waits instead of trusting what held before. The settings process never
/// refreshes the presence and has no engine to answer, so it keeps listing candidates: there nothing is marked (`isSettingsProcess`,
/// the explicit role).
extension NativeOverflowPresence {
    /// A display change: every answer reads "can't tell" and every listing is dropped.
    func didChangeScreens(displays: Set<CGDirectDisplayID>, isSettingsProcess: Bool = SettingsProcessApp.isRequested) {
        noteInvalidation(displays: displays, isSettingsProcess: isSettingsProcess)
        invalidate()
    }

    /// The engine dropped what it had kept (MenuBarAgent restarted, or the controller saw the displays change under it): the
    /// answers read "can't tell" until the engine answers from evidence taken after this.
    func didResetEngine(displays: Set<CGDirectDisplayID>, isSettingsProcess: Bool = SettingsProcessApp.isRequested) {
        if isSettingsProcess { return invalidate() }
        noteInvalidation(displays: displays, isSettingsProcess: isSettingsProcess)
        invalidate()
    }
}
