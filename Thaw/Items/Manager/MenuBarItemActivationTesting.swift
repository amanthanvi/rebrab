//
//  MenuBarItemActivationTesting.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

#if DEBUG
import CoreGraphics
import MenuBarModel

/// Hosted tests inspect the manager's inputs before it resolves a fallback or performs input.
@MainActor
enum MenuBarItemActivationTesting {
    static var intercept: ((MenuBarItemManager, MenuBarItem, CGDirectDisplayID?, CGMouseButton, ItemClickModifiers) -> MenuBarItemActivationOutcome?)?
}
#endif
