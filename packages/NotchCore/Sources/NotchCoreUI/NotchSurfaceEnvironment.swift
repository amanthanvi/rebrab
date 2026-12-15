//
//  NotchSurfaceEnvironment.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

/// Which surface a module's tray page is drawn on: the notch, or the Floating Capsule's pop-out
/// on a display without one. A module may draw differently there, as Now Playing's glow does
/// (NS-CAP-004).
public enum NotchSurfaceKind: Sendable, Equatable {
    case notch
    case capsule
}

public extension EnvironmentValues {
    /// The surface the tray page is drawn on; the Island sets it.
    @Entry var notchSurface: NotchSurfaceKind = .notch
    /// The display whose Island draws the tray page; the Island sets it. Nil outside an Island.
    @Entry var notchDisplayID: CGDirectDisplayID?
}
