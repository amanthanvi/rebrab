//
//  SystemMenuBarAutohide.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import CoreGraphics
import MenuBarModel

// How Rebrab hides and reveals the system menu bar.
// The preference `_HIHideMenuBar` and the distributed notification
// are undocumented: ADR 0014's register lists them, with the on-screen check below as the fallback.

/// The system's auto-hide setting for the desktop, `_HIHideMenuBar` in the global preferences.
@MainActor
protocol MenuBarAutohideStoring: AnyObject {
    /// The stored value, or nil when it was never written.
    func hidesOnDesktop() -> Bool?
    /// Writes the desktop half and tells the system. False when the write didn't reach the preferences or doesn't read back.
    func setHidesOnDesktop(_ hidden: Bool) -> Bool
    /// Tells the system again that the setting changed, for a change that didn't show.
    func notifyChanged()
}

/// The real store: CFPreferences for the current user in the global domain, as System Settings writes it, and the
/// distributed notification the system listens for. Writing the preference alone changes nothing on screen.
@MainActor
final class SystemMenuBarAutohideStore: MenuBarAutohideStoring {
    nonisolated static let hideKey = "_HIHideMenuBar"
    /// The same name MenuBarManager listens for.
    static let changedNotification = DistributedNotificationCenter.menuBarHidingChangedNotification

    func hidesOnDesktop() -> Bool? {
        Self.storedHidesOnDesktop()
    }

    /// The stored value, readable from any process: the system reports it, unlike the per-Space overrides.
    nonisolated static func storedHidesOnDesktop() -> Bool? {
        storedBool(hideKey)
    }

    nonisolated private static func storedBool(_ key: String) -> Bool? {
        // Another process (System Settings) may have written since this one last read.
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let value = CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    func setHidesOnDesktop(_ hidden: Bool) -> Bool {
        CFPreferencesSetValue(
            Self.hideKey as CFString, hidden as CFBoolean, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost
        )
        // The synchronize says whether the write reached the preferences; the read-back says what they now hold.
        guard CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { return false }
        notifyChanged()
        return hidesOnDesktop() == hidden
    }

    func notifyChanged() {
        DistributedNotificationCenter.default().postNotificationName(
            Self.changedNotification, object: nil, userInfo: nil, deliverImmediately: true
        )
    }
}

/// Whether the system menu bar is on screen, read from the window server. A read-back of the preference can't say: the
/// failure the spike saw left the preference at its new value and the bar as it was.
///
/// Every answer is positive evidence or nil. A display with no bar window of its own (Displays have separate Spaces off, or
/// the window list couldn't be read) is nil, and nil is treated as "the bar is there", as ADR 0014's register says.
@MainActor
protocol MenuBarVisibilityReading: AnyObject {
    /// Whether the bar is drawn on the display the pointer is on: false only when that display has a bar window and none is on
    /// screen, nil when it can't be told.
    func isBarDrawnOnPointerDisplay() -> Bool?
    /// The same for the display a change of the setting is judged on: the pointer's display when Displays have separate
    /// Spaces, otherwise the primary one, which is the only display with a bar.
    func isBarDrawnOnJudgedDisplay() -> Bool?
    /// Whether the judged display shows a full-screen Space, where the system hides the bar by its own rules.
    func isFullScreenSpaceOnJudgedDisplay() -> Bool
    /// Whether the pointer is within the bar's height of the top of its display, where it reveals a hidden bar itself.
    func isPointerInTopBand() -> Bool
}

@MainActor
final class SystemMenuBarVisibility: MenuBarVisibilityReading {
    private func pointerScreen() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) }
    }

    private func judgedScreen() -> NSScreen? {
        NSScreen.screensHaveSeparateSpaces ? pointerScreen() : NSScreen.screens.first
    }

    func isBarDrawnOnPointerDisplay() -> Bool? {
        pointerScreen()?.isSystemMenuBarDrawn()
    }

    func isBarDrawnOnJudgedDisplay() -> Bool? {
        judgedScreen()?.isSystemMenuBarDrawn()
    }

    func isFullScreenSpaceOnJudgedDisplay() -> Bool {
        judgedScreen().map(OverlaySpaceLookup.isFullscreenSpace(on:)) ?? false
    }

    func isPointerInTopBand() -> Bool {
        guard let screen = pointerScreen() else { return false }
        return Self.isInTopBand(pointerY: NSEvent.mouseLocation.y, displayMaxY: screen.frame.maxY, barHeight: screen.getMenuBarHeightEstimate())
    }

    /// Whether a pointer at pointerY (bottom-left origin) is within barHeight of the top edge at displayMaxY.
    nonisolated static func isInTopBand(pointerY: CGFloat, displayMaxY: CGFloat, barHeight: CGFloat) -> Bool {
        displayMaxY - pointerY <= barHeight
    }
}

/// Moves the pointer along a RevealGesture path, which is what makes an auto-hidden bar slide down.
@MainActor
protocol PointerMoving: AnyObject {
    /// Whether events may be posted, asked without a prompt.
    var canPost: Bool { get }
    /// The pointer position and the bounds of the display it is on, in global display coordinates.
    func pointerAndDisplay() -> (pointer: CGPoint, display: CGRect)?
    /// Puts the pointer at a point, once. Each warp suppresses local mouse input for a moment, so it is not repeated.
    func warp(to point: CGPoint)
    /// Posts a movement of the pointer to a point.
    func postMove(to point: CGPoint)
}

@MainActor
final class SystemPointerMover: PointerMoving {
    var canPost: Bool {
        AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }

    func pointerAndDisplay() -> (pointer: CGPoint, display: CGRect)? {
        guard let pointer = CGEvent(source: nil)?.location else { return nil }
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(pointer, 1, &display, &count) == .success, count == 1 else { return nil }
        return (pointer, CGDisplayBounds(display))
    }

    func warp(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
    }

    func postMove(to point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
}
