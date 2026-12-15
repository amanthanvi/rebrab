//
//  UnavailableModuleDirectory.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

// Rebrab's stand-in for the directory of Apple's Control Center modules, until Rebrab has its own (M2 S7).
// docs/MENUBAR_CONTROL_BOUNDARY.md lists the seams, their callers and what this stub turns off.

/// Knows no governable Apple extras, so switched-off ones get no placeholder.
nonisolated struct UnavailableModuleDirectory: MenuBarModuleDirectory {
    func governableMenuExtraTitle(forItemIdentifier _: String) -> String? {
        nil
    }
}
