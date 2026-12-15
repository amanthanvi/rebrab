//
//  MenuBarManager+NativeHiding.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

extension MenuBarManager {
    /// Native-hidden apps intentionally publish no items.
    var nativeHiddenBundleIDs: Set<String> {
        sectionController.appsHiddenBySystemSwitch
    }

    /// Apps native hiding could not switch off; their icons stay on the bar.
    var nativeUntrackedBundleIDs: Set<String> {
        sectionController.appsWithoutSystemSwitch
    }

    /// Apps native hiding leaves alone because their switch changed in System Settings after it hid them.
    var nativeLeftAloneBundleIDs: Set<String> {
        sectionController.appsChangedInSystemSettings
    }
}
