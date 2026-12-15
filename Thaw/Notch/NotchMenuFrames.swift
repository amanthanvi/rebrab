//
//  NotchMenuFrames.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The frontmost app's settled menu frame on each screen the Island draws on (ADR 0016 §1).
///
/// The left ear draws only beside menus known to end left of it, and the Floating Capsule sits
/// in the room after them. Right after an app switch the frame can still be the outgoing app's,
/// so a switch starts ApplicationMenuFrameSettle, the overlay's settle, on each screen. Meanwhile
/// the left ear has no frame, so the incoming app's menus are never covered, and the capsule keeps
/// the last settled one, except that a read showing longer menus takes the room back at once: the
/// ear grows, and the pill moves into more room, only once the settle is done.
@MainActor
final class NotchMenuFrames {
    /// Reads a screen's live frame, past AX's per-app cache.
    private let read: @MainActor (NSScreen) -> CGRect?
    /// Whether a screen's bar reflows on an app switch, so its reads must settle. Every display's
    /// bar changes with the app in front, so every screen settles; tests may read once.
    private let reflows: @MainActor (NSScreen) -> Bool
    private let sleep: @MainActor (Duration) async -> Void

    private var settled: [CGDirectDisplayID: CGRect] = [:]
    private var settling: [CGDirectDisplayID: Task<Void, Never>] = [:]

    /// Runs after a settle ends or a recheck finds the frame moved.
    var onChange: (() -> Void)?

    init(
        read: @escaping @MainActor (NSScreen) -> CGRect? = { $0.getApplicationMenuFrame(bypassCache: true) },
        reflows: @escaping @MainActor (NSScreen) -> Bool = { _ in true },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.read = read
        self.reflows = reflows
        self.sleep = sleep
    }

    /// The frame the left ear may trust: the settled one, and none while a settle runs.
    func leftEarFrame(for screen: NSScreen) -> CGRect? {
        settling[screen.displayID] == nil ? settled[screen.displayID] : nil
    }

    /// The frame the capsule's room starts after: the last settled one, kept through a settle.
    func capsuleFrame(for screen: NSScreen) -> CGRect? {
        settled[screen.displayID]
    }

    /// Whether a settle is running on a screen, for tests.
    func isSettling(_ screen: NSScreen) -> Bool {
        settling[screen.displayID] != nil
    }

    /// After an app switch, or as the suite starts: settles each screen's frame again. A newer
    /// switch replaces a settle still running.
    func settle(_ screens: [NSScreen], retrying: Bool = true) {
        for screen in screens {
            let id = screen.displayID
            settling[id]?.cancel()
            let readsOnce = !reflows(screen)
            // The retry stays inside this task, so a newer settle and reset() cancel it too.
            settling[id] = Task { [weak self, read, sleep] in
                var attempts = retrying ? 2 : 1
                while true {
                    let frame = await ApplicationMenuFrameSettle.run(
                        readsOnce: readsOnce,
                        read: { read(screen) },
                        onChange: { frame in
                            guard !Task.isCancelled else { return }
                            self?.menusMayHaveGrown(frame, on: id)
                        },
                        sleep: sleep
                    )
                    guard !Task.isCancelled, let self else { return }
                    attempts -= 1
                    // A settle that never agreed leaves the frame unknown, no left ear and no
                    // pill, and tries once more a second later.
                    settled[id] = frame
                    if frame != nil || attempts == 0 {
                        settling[id] = nil
                        onChange?()
                        return
                    }
                    onChange?()
                    await sleep(.seconds(1))
                    guard !Task.isCancelled else { return }
                }
            }
        }
        if !screens.isEmpty {
            // The left ear stops trusting the outgoing app's frame at once.
            onChange?()
        }
    }

    /// A read during a settle showing menus longer than the settled ones: the capsule's room
    /// shrinks at once rather than leave the pill over the incoming app's menus.
    private func menusMayHaveGrown(_ frame: CGRect, on id: CGDirectDisplayID) {
        guard let current = settled[id], frame.maxX > current.maxX else { return }
        settled[id] = frame
        onChange?()
    }

    /// One fresh read, as the pointer enters a drawn left ear, after a click and every 60 s while
    /// one is drawn. A settle that is running decides instead.
    func recheck(_ screen: NSScreen) {
        let id = screen.displayID
        guard settling[id] == nil else { return }
        let latest = read(screen)
        guard latest != settled[id] else { return }
        settled[id] = latest
        onChange?()
    }

    /// Cancels every settle and forgets every frame, as the suite stops.
    func reset() {
        settling.values.forEach { $0.cancel() }
        settling.removeAll()
        settled.removeAll()
    }
}
