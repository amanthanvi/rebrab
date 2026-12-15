//
//  RunningApps.swift
//  Project: Rebrab
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

public enum RunningApps {
    /// NSWorkspace can list one pid twice, and gives -1 to every app with no
    /// process yet. Either made a unique-keys dictionary trap at launch.
    public static func bundleIDsByPID(_ applications: [(pid: pid_t, bundleID: String)]) -> [pid_t: String] {
        var result: [pid_t: String] = [:]
        for (index, app) in applications.enumerated() {
            // An app with no pid still counts as running, under a key of its own.
            let key = app.pid > 0 ? app.pid : pid_t(-(index + 1))
            result[key] = result[key] ?? app.bundleID
        }
        return result
    }
}
