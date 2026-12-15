//
//  HUDSessionState.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics

/// The session's half of admission (S10 plan §4): the screen locked, a screen saver running, or the
/// session off the console keep the HUD from showing. Each is known or unknown, and unknown fails
/// closed: keys pass. The lock and screen-saver notifications are delivered immediately, since a menu
/// bar app is almost never active and the default would hold them until it is. A start notification is
/// latched: it holds through every refresh, its own included, even while the source still says
/// otherwise, until its stop notification or the timer's tick, which reads the sources alone and so
/// also corrects a missed start or stop (council r3 #4).
@MainActor
final class HUDSessionState {
    struct Reading: Sendable, Equatable {
        var onConsole: Bool
        /// Nil when the session's lock field is present but malformed.
        var locked: Bool?
    }

    var onChange: () -> Void = { /* Nothing listens yet. */ }
    private let readSession: @MainActor () -> Reading?
    private let readSaver: @MainActor () -> Bool?
    private var locked: Bool?
    private var screenSaver: Bool?
    private var onConsole: Bool?
    /// A lock or screen-saver start notification, held until its stop or the next tick.
    private var notified: (locked: Bool?, saver: Bool?) = (nil, nil)
    private var listener: HUDSessionListener?

    init(readSession: @escaping @MainActor () -> Reading? = HUDSessionState.sessionReading, readSaver: @escaping @MainActor () -> Bool? = HUDSessionState.saverRunning) {
        self.readSession = readSession
        self.readSaver = readSaver
        refreshFromSource()
    }

    /// A session that always allows, or never does, with no screen saver: for tests.
    convenience init(_ allows: @escaping @MainActor () -> Bool) {
        self.init(readSession: { Reading(onConsole: allows(), locked: false) }, readSaver: { false })
    }

    /// The window server's session dictionary, or nil when it can't be read.
    nonisolated static func sessionReading() -> Reading? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        return Reading(onConsole: (session[kCGSessionOnConsoleKey as String] as? Bool) ?? false, locked: lockField(session["CGSSessionScreenIsLocked"]))
    }

    /// The lock field. On macOS 27.2 it is absent while the session is unlocked (read on the test Mac,
    /// unlocked, 2026-11-28), so absent is unlocked; a value that isn't a Boolean is unknown, which
    /// fails closed. The attended lock check on the user's list confirms it.
    nonisolated static func lockField(_ value: Any?) -> Bool? {
        guard let value else { return false }
        return value as? Bool
    }

    /// Whether the screen saver's process runs.
    static func saverRunning() -> Bool? {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.ScreenSaver.Engine" }
    }

    /// Every input known, and none keeping the HUD away.
    var allowsHUD: Bool {
        onConsole == true && locked == false && screenSaver == false
    }

    /// At each refresh: the session and the screen saver from their sources, under any latched start.
    /// At the timer's tick the latches are cleared first, so the sources alone decide.
    func refreshFromSource(tick: Bool = false) {
        if tick { notified = (nil, nil) }
        let session = readSession()
        onConsole = session?.onConsole
        locked = notified.locked == true ? true : session?.locked ?? nil
        let saver = readSaver()
        screenSaver = notified.saver == true ? true : saver
    }

    /// A lock, screen-saver or session notification, on the main actor.
    func received(_ name: String) {
        switch name {
        case HUDSessionListener.locked:
            notified.locked = true
            locked = true
        case HUDSessionListener.unlocked:
            notified.locked = nil
            refreshFromSource()
        case HUDSessionListener.saverStarted:
            notified.saver = true
            screenSaver = true
        case HUDSessionListener.saverStopped:
            notified.saver = nil
            refreshFromSource()
        default:
            refreshFromSource()
        }
        onChange()
    }

    func start() {
        let listener = HUDSessionListener { [weak self] name in self?.received(name) }
        listener.start()
        self.listener = listener
    }

    func stop() {
        listener?.stop()
        listener = nil
    }
}

/// The lock, screen-saver and session notifications, registered to be delivered at once even while
/// Rebrab isn't the active app.
final class HUDSessionListener: NSObject, @unchecked Sendable {
    static let locked = "com.apple.screenIsLocked"
    static let unlocked = "com.apple.screenIsUnlocked"
    static let saverStarted = "com.apple.screensaver.didstart"
    static let saverStopped = "com.apple.screensaver.didstop"

    private let handle: @MainActor (String) -> Void

    init(handle: @escaping @MainActor (String) -> Void) {
        self.handle = handle
    }

    func start() {
        let distributed = DistributedNotificationCenter.default()
        for name in [Self.locked, Self.unlocked, Self.saverStarted, Self.saverStopped] {
            distributed.addObserver(self, selector: #selector(received(_:)), name: Notification.Name(name), object: nil, suspensionBehavior: .deliverImmediately)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(received(_:)), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(received(_:)), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func received(_ notification: Notification) {
        let name = notification.name.rawValue
        let handle = handle
        // Inline when it already arrives on main, so nothing can run between it and the refusal.
        guard !Thread.isMainThread else {
            MainActor.assumeIsolated { handle(name) }
            return
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handle(name) }
        }
    }
}
