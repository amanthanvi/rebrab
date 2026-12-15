//
//  IslandScreen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// A screen the Island draws on: a notch, or the Floating Capsule on a display without one.
public struct IslandScreen {
    public var displayID: CGDirectDisplayID
    public var screen: NSScreen
    public var metrics: NotchScreenMetrics
    /// The menu bar's height; the open tray stays as narrow as the notch and its ears within it.
    public var barHeight: CGFloat

    /// The bar's empty middle the Floating Capsule sits in, on a display without a notch; nil
    /// on a notched one. A capsule's `metrics.notch` is its idle pill, inside this room.
    public var capsuleRoom: ClosedRange<CGFloat>?

    public init(displayID: CGDirectDisplayID, screen: NSScreen, metrics: NotchScreenMetrics, barHeight: CGFloat? = nil) {
        self.displayID = displayID
        self.screen = screen
        self.metrics = metrics
        self.barHeight = max(barHeight ?? metrics.notch.height, metrics.notch.height)
    }

    /// The Floating Capsule on a display without a notch (NS-CAP-001): the same shell, its idle
    /// pill standing in for the notch. Nil when the room is narrower than the pill, so nothing
    /// is drawn collapsed.
    /// `screenFrame` is the screen's frame unless given; tests give one off every display.
    public static func capsule(
        displayID: CGDirectDisplayID,
        screen: NSScreen,
        room: ClosedRange<CGFloat>?,
        barHeight: CGFloat,
        screenFrame: CGRect? = nil
    ) -> IslandScreen? {
        let frame = screenFrame ?? screen.frame
        guard let room,
              let pill = IslandGeometry.capsulePill(room: room, screenFrame: frame, barHeight: barHeight)
        else { return nil }
        var capsule = IslandScreen(
            displayID: displayID,
            screen: screen,
            metrics: NotchScreenMetrics(screenFrame: frame, notch: pill),
            barHeight: barHeight
        )
        capsule.capsuleRoom = room
        return capsule
    }

    public var isCapsule: Bool {
        capsuleRoom != nil
    }

    /// The arbiter's Surface ID for this screen's Island.
    public var surfaceID: String {
        isCapsule ? "capsule-\(displayID)" : "notch-\(displayID)"
    }
}
