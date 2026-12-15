//
//  MenuBarPresentationControlling.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

/// Controls how macOS presents the system menu bar.
///
/// The one global control is macOS's own "Automatically hide and show the menu bar" setting: `_HIHideMenuBar`
/// in the global preferences, applied by posting `AppleInterfaceMenuBarHidingChangedNotification`, the pair System
/// Settings writes and posts (ADR 0014's register). That setting is the person's: it persists by itself, stays as
/// it is when Rebrab quits, and Rebrab mirrors it rather than keeping or replaying a copy. Everything per Space
/// answers false, because macOS has no public control that scopes the setting to one Space.
@MainActor
public protocol MenuBarPresentationControlling: AnyObject {
    /// Whether the platform surface exists on this system.
    ///
    /// Calls on an unsupported system are no-ops returning false rather than
    /// crashing, so callers may skip this check for fire-and-forget actions.
    var isSupported: Bool { get }

    /// Reveals an auto-hidden system menu bar on the display the pointer is on, as the person's hand would: the pointer
    /// goes to the top edge and moves against it (about 1.75 s), and the bar slides down and stays while the pointer is
    /// there. It acts only while the bar is hidden there, and stops as soon as it shows. Needs Accessibility to post the
    /// movements; false without it, or when a later call replaced this one. True when the bar is shown at the end,
    /// including when it already was and nothing was moved.
    @discardableResult
    func revealSystemMenuBar() async -> Bool

    /// Hides (or shows) the system menu bar on the desktop by changing macOS's own "Automatically hide and show the menu
    /// bar" setting (`_HIHideMenuBar`), exactly as System Settings does. The change is the person's, so it stays as it is
    /// after Rebrab quits, and Rebrab mirrors the setting rather than keeping its own copy. False when the write failed or
    /// the bar didn't follow after one more try.
    @discardableResult
    func setSystemMenuBarHidden(_ hidden: Bool) async -> Bool

    /// Enables or disables auto-show, the hover-at-the-top-edge reveal.
    @discardableResult
    func setSystemMenuBarAutoShowEnabled(_ enabled: Bool) async -> Bool

    // MARK: Per-Space behavior

    /// Hides (or restores) the menu bar in one Space only, leaving other
    /// Spaces untouched. spaceID is the CGS Space identifier.
    @discardableResult
    func setSystemMenuBarHidden(_ hidden: Bool, spaceID: UInt64) async -> Bool

    /// Disables (or re-enables) hover auto-show in one Space only.
    @discardableResult
    func setSystemMenuBarAutoShowDisabled(_ disabled: Bool, spaceID: UInt64) async -> Bool

    /// Sets the auto-hidden reveal-strip height in one Space only, a control
    /// macOS itself does not expose anywhere.
    @discardableResult
    func setSystemMenuBarAutohideHeight(_ height: Double, spaceID: UInt64) async -> Bool

    /// Drops all per-Space menu bar overrides for spaceID, restoring the
    /// system default behavior.
    @discardableResult
    func clearSystemMenuBarOverrides(forSpace spaceID: UInt64) async -> Bool

    /// Makes a user (non-fullscreen) Space's menu bar take the fullscreen
    /// appearance. Accepted by the agent on macOS 27; the visual effect has
    /// not yet been confirmed by eye, so treat the first production use as the
    /// confirmation.
    @discardableResult
    func setFullScreenAppearanceOnUserSpace(_ enabled: Bool) async -> Bool
}
