//
//  ArtworkSession.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The session dictionary is checked on every request. Also retire outstanding lookups
/// immediately on sleep, screen lock, screen saver and fast user switching.
@MainActor
final class ArtworkSession: NSObject {
    private let changed: (Bool) -> Void
    private var pending = Set<Notification.Name>()
    private static let lock = Notification.Name("com.apple.screenIsLocked")
    private static let unlocked = Notification.Name("com.apple.screenIsUnlocked")
    private static let saver = Notification.Name("com.apple.screensaver.didstart")
    private static let saverDone = Notification.Name("com.apple.screensaver.didstop")
    private static let resumes: [Notification.Name: Notification.Name] = [
        unlocked: lock, saverDone: saver,
        NSWorkspace.didWakeNotification: NSWorkspace.willSleepNotification,
        NSWorkspace.screensDidWakeNotification: NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidBecomeActiveNotification: NSWorkspace.sessionDidResignActiveNotification,
    ]

    init(changed: @escaping (Bool) -> Void) {
        self.changed = changed
        super.init()
        let distributed = DistributedNotificationCenter.default()
        for name in [Self.lock, Self.unlocked, Self.saver, Self.saverDone] {
            distributed.addObserver(self, selector: #selector(received(_:)), name: name, object: nil, suspensionBehavior: .deliverImmediately)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            workspace.addObserver(self, selector: #selector(received(_:)), name: name, object: nil)
        }
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc nonisolated private func received(_ notification: Notification) {
        let name = notification.name
        if Thread.isMainThread {
            MainActor.assumeIsolated { observe(name) }
        } else {
            DispatchQueue.main.async { [weak self] in self?.observe(name) }
        }
    }

    func observe(_ name: Notification.Name) {
        if let blocker = Self.resumes[name] {
            pending.remove(blocker)
        } else {
            pending.insert(name)
        }
        changed(!pending.isEmpty)
    }
}
