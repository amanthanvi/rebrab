//
//  HostProcess.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// Telling Rebrab from its Settings window. Both are processes of the same executable under the same bundle ID, and
/// Rebrab starts the Settings one as its own child. So a process is a main Rebrab unless its parent is another
/// running Rebrab process. This only decides when to ask Rebrab for something again; it doesn't choose where a request goes.
enum HostProcess {
    /// Whether a process is a main Rebrab.
    /// - Parameters:
    ///   - parent: Its parent process, or nil when the lookup failed, which counts as main so the module asks.
    ///   - runningHostProcesses: The other processes running with the host's bundle ID.
    static func isMain(parent: pid_t?, runningHostProcesses: Set<pid_t>) -> Bool {
        guard let parent else { return true }
        return !runningHostProcesses.contains(parent)
    }

    /// The parent of a process, as the kernel gives it, or nil when the process can't be looked up.
    static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
