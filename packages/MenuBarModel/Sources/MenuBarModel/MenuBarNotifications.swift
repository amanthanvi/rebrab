//
//  MenuBarNotifications.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

public extension Notification.Name {
    /// Posted after MenuBarAgent's layout table changed, by anyone or by
    /// Rebrab itself, so views showing the order can read it again.
    static let menuBarLayoutTableDidChange = Notification.Name("Rebrab.menuBarLayoutTableDidChange")

    /// Posted when a Layout section starts or stops being a drag's drop
    /// target. userInfo["section"] holds the section's raw value and
    /// userInfo["active"] whether it is the target now.
    static let layoutBarDropTargetDidChange = Notification.Name("Rebrab.layoutBarDropTargetDidChange")
}
