//
//  ActionEnvironment.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What came of running an action.
enum ActionOutcome: Equatable, Sendable {
    case ran
    /// The person said no when asked, so nothing was done and nothing more is said.
    case cancelled
    /// Nothing was sent: the action isn't allowed, the person said no, or macOS didn't grant what it needs.
    case refused(String)
    case failed(String)
}

enum AppleEventResult: Equatable, Sendable {
    case done
    /// macOS refused to let Rebrab Widgets control the app. Nothing more is sent.
    case notAuthorized
    /// The app didn't answer within the time given. It may still be working.
    case timedOut
    case failed
}

/// Whether macOS has already let Rebrab Widgets control an app, read without asking.
enum ControlConsent: Equatable, Sendable {
    case granted
    /// macOS hasn't been asked, so using the app would raise the Automation question.
    case wouldAsk
    case denied
    /// The answer couldn't be read.
    case unknown
}

enum ShortcutPost: Equatable, Sendable {
    case posted
    /// The keyboard layout in use has no key that types the shortcut's character.
    case noSuchKey(String)
    /// The key types the character only with ⇧, which the shortcut doesn't hold (⌃9 on AZERTY): nothing was posted.
    case needsShift(String)
    case failed
}

/// Everything an action does to the Mac, so the decisions around it are tested without doing it.
@MainActor
protocol ActionEnvironment: AnyObject {
    func open(_ url: URL) -> Bool
    func beep()
    func openTrash() -> Bool
    func startScreenSaver() -> Bool
    func setMuted(_ change: UtilityChange) -> Bool
    /// Runs the script off the main thread, with a time limit. Asks macOS to allow the control the
    /// first time; the answer is remembered by macOS.
    func runAppleScript(_ source: String, timeout: TimeInterval) async -> AppleEventResult
    /// Asks macOS to allow control of the app, off the main thread and with no time limit, so the person can read the
    /// question. `.done` when allowed or when the app isn't running yet, `.notAuthorized` when refused.
    func authorizeControl(of bundleID: String) async -> AppleEventResult
    /// Whether macOS already lets Rebrab Widgets control the app. Never asks, so it raises no prompt.
    func controlConsent(of bundleID: String) async -> ControlConsent
    /// Whether Rebrab Widgets may post keyboard events. Never asks.
    func canPostEvents() -> Bool
    /// Whether Rebrab Widgets is the frontmost app, where a posted shortcut would land in its own windows.
    func isFrontmost() -> Bool
    func post(_ shortcut: KeyboardShortcut) -> ShortcutPost
    func readCreateDesktop() -> DesktopIconsPlan.Raw?
    func writeCreateDesktop(_ write: DesktopIconsPlan.Write)
    /// Quits Finder, waits for it to be gone, and starts it again. Whether it is running again.
    func restartFinder() async -> Bool
    var desktopIconsBackup: DesktopIconsPlan.Backup? { get set }
    /// Asks, and returns whether the person agreed.
    func confirm(title: String, message: String, confirmTitle: String) -> Bool
    func runProgram(_ path: String, timeout: TimeInterval) async -> Bool
}
