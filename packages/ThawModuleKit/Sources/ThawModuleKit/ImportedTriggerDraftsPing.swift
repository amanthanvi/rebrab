//
//  ImportedTriggerDraftsPing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Rebrab's note to the Triggers module that trigger drafts from an import are waiting for it to look at.
///
/// It carries nothing: no user info, no object. The drafts are in Rebrab's own defaults, under a key the module reads,
/// and the notification only says "look again". Anyone can post it, so a module must treat it as a hint and take
/// nothing from it that the key itself would not give, which the module checks as it reads the key
/// (``ImportedTriggerDraftLimits``).
public enum ImportedTriggerDraftsPing {
    /// Posted by Rebrab after an import has written drafts. Like the profile notifications it starts with the bundle ID of
    /// the Rebrab that posts it, so a debug build and a release build don't hear each other.
    public static func notificationName(hostBundleIdentifier: String) -> Notification.Name {
        Notification.Name("\(hostBundleIdentifier).module.triggers.drafts")
    }

    /// Calls `handler` each time the ping for this Rebrab arrives, and nothing else: the notification's content is never read.
    /// Another Rebrab's ping, which has another name, doesn't call it. Keep the returned observer for as long as the ping matters.
    public static func observe(
        hostBundleIdentifier: String,
        center: NotificationCenter = DistributedNotificationCenter.default(),
        queue: OperationQueue? = .main,
        handler: @escaping @Sendable () -> Void
    ) -> any NSObjectProtocol {
        center.addObserver(forName: notificationName(hostBundleIdentifier: hostBundleIdentifier), object: nil, queue: queue) { _ in handler() }
    }
}
