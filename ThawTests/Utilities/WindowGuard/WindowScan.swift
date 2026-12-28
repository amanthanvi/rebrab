//
//  WindowScan.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// The window server's own list of what the test host has on screen, which doesn't depend on which AppKit call ordered a
/// window in (an alert's modal run, a sheet, a private path). Only the fields below are read; no window's name or contents.
nonisolated enum WindowScan {
    struct Seen: Equatable {
        let number: Int
        let layer: Int
        let alpha: Double
        let bounds: CGRect
    }

    /// The host's on-screen windows that can be seen: alpha above 0, bounds meeting a display.
    static func visibleWindows(ofProcess pid: pid_t = ProcessInfo.processInfo.processIdentifier) -> [Seen] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return seen(in: info, process: pid, displays: displayBounds())
    }

    /// Pure, for the witness: the windows of `process`, or of any process when nil, in `info` that a person could see on
    /// `displays`.
    static func seen(in info: [[String: Any]], process pid: pid_t?, displays: [CGRect]) -> [Seen] {
        info.compactMap { window in
            guard pid == nil || (window[kCGWindowOwnerPID as String] as? Int32) == pid,
                  let number = window[kCGWindowNumber as String] as? Int,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  displays.contains(where: { $0.intersects(bounds) })
            else { return nil }
            return Seen(number: number, layer: window[kCGWindowLayer as String] as? Int ?? 0, alpha: alpha, bounds: bounds)
        }
    }

    /// Whether the window server's list has this window on a display, with alpha above 0.
    static func isOnScreen(windowNumber: Int, in info: [[String: Any]], displays: [CGRect]) -> Bool {
        seen(in: info, process: nil, displays: displays).contains { $0.number == windowNumber }
    }

    static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }
}
