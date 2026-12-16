//
//  NotchModuleAccess.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Synchronization

/// Every start receives a new lease. Stopping the module also retires callbacks
/// and network gates retained by in-flight work, even if the same ID restarts.
nonisolated final class NotchModuleAccess: Sendable {
    private let active = Mutex(true)

    var isActive: Bool {
        active.withLock { $0 }
    }

    func retire() {
        active.withLock { $0 = false }
    }
}
