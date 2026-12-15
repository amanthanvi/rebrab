//
//  ProfileSettingsPane+Presets.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

extension ProfileSettingsPane {
    /// Adds the macOS Defaults preset (PRF-016) as a profile. It isn't applied here; the person
    /// applies it like any other profile.
    func addMacOSDefaultsProfile() {
        runner.run(.createMacOSDefaults)
    }
}
