//
//  DisplaySettingsManager+SystemSpacing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension DisplaySettingsManager {
    /// Reads the current system value for NSStatusItemSpacing from the byHost
    /// global domain. Returns nil when the key is unset, letting callers
    /// distinguish "user has explicitly configured spacing" from "macOS
    /// default applies".
    static func currentSystemSpacing() -> Int? {
        SystemSpacingStore.current.read("NSStatusItemSpacing")
    }
}
