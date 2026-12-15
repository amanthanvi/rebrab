//
//  ItemSpotlightTracker.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Pairs each outline a Layout tile lights with its release. It records the identity it lit, not the tile's current item, so
/// a tile that was recycled for another item, or removed from its window, still puts out the outline it put up.
@MainActor
final class ItemSpotlightTracker {
    /// Delays hover spotlighting so sweeping across the editor doesn't flash an outline on every tile.
    static let hoverDelay: Duration = .milliseconds(150)

    private let spotlighting: () -> (any MenuBarItemSpotlighting)?
    private var task: Task<Void, Never>?
    /// Ends the outline when the app hides or the tile's window goes into the Dock: neither sends the tile a mouseExited.
    private var lifecycle: [Task<Void, Never>] = []
    /// The identity this tracker's outline is up for, nil when none is.
    private(set) var litIdentifier: String?

    var isWatchingLifecycle: Bool {
        !lifecycle.isEmpty
    }

    var isLit: Bool {
        litIdentifier != nil
    }

    /// Where the app and window notifications come from, a test's own center so its posts reach no other tracker.
    private let notifications: NotificationCenter

    init(
        notifications: NotificationCenter = .default,
        spotlighting: @escaping () -> (any MenuBarItemSpotlighting)? = { MenuBarPresentationProvider.itemSpotlighting }
    ) {
        self.notifications = notifications
        self.spotlighting = spotlighting
    }

    /// Lights the item after the hover delay. Nothing for an item with no identity (a control item).
    func begin(identifier: String?, window: NSWindow? = nil, delay: Duration = ItemSpotlightTracker.hoverDelay) {
        guard let identifier, let spotlighting = spotlighting() else { return }
        task?.cancel()
        task = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let landed = await spotlighting.setItemSpotlighted(true, forItemIdentifier: identifier)
            guard let self, !Task.isCancelled else {
                // The pointer left while the outline was going up: pair the true with its false.
                if landed { await spotlighting.setItemSpotlighted(false, forItemIdentifier: identifier) }
                return
            }
            litIdentifier = landed ? identifier : nil
            if landed { watchLifecycle(of: window) }
        }
    }

    private func watchLifecycle(of window: NSWindow?) {
        lifecycle.forEach { $0.cancel() }
        let center = notifications
        let hidden = Task { @MainActor [weak self] in
            for await _ in center.notifications(named: NSApplication.didHideNotification) {
                self?.end()
                return
            }
        }
        lifecycle = [hidden]
        guard let window else { return }
        lifecycle.append(Task { @MainActor [weak self, weak window] in
            for await _ in center.notifications(named: NSWindow.willMiniaturizeNotification, object: window) {
                self?.end()
                return
            }
        })
    }

    /// Puts out the outline this tracker put up, if one is up, and drops a light still waiting for its delay.
    func end() {
        task?.cancel()
        task = nil
        lifecycle.forEach { $0.cancel() }
        lifecycle = []
        guard let identifier = litIdentifier, let spotlighting = spotlighting() else { return }
        litIdentifier = nil
        Task { await spotlighting.setItemSpotlighted(false, forItemIdentifier: identifier) }
    }
}
