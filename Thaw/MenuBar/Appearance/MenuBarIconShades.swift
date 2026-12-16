//
//  MenuBarIconShades.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Observation

/// Retains only light or dark, never a thumbnail. The thumbnail reader and the existing glass
/// reader can both supply it. Neither waits for or requests a capture from the other.
@MainActor
@Observable
final class MenuBarIconShades {
    typealias Completion = @MainActor @Sendable (MenuBarIconShade) -> Void

    /// Only the running app installs a receiver. The settings process uses its own preview sample.
    private(set) static weak var active: MenuBarIconShades?

    @ObservationIgnored private var accepts: (CGDirectDisplayID) -> Bool
    @ObservationIgnored private var serial: UInt64 = 0
    @ObservationIgnored private var outstanding = [CGDirectDisplayID: UInt64]()
    private var values = [CGDirectDisplayID: MenuBarIconShade]()

    init(accepts: @escaping (CGDirectDisplayID) -> Bool = { _ in false }) {
        self.accepts = accepts
    }

    subscript(display: CGDirectDisplayID) -> MenuBarIconShade? {
        guard let value = values[display], accepts(display) else { return nil }
        return value
    }

    func observe(_ permissions: AppPermissions, wanted: @escaping (NSScreen) -> Bool) -> AnyCancellable {
        Self.active = self
        accepts = { [weak permissions] display in
            guard permissions?.screenRecording.hasPermission == true, let screen = NSScreen.screen(for: display) else { return false }
            return wanted(screen) && !ScreenLock.isLocked
        }
        let transitions = permissions.watch.transitions()
        let task = Task { [weak self] in
            for await change in transitions where change.grant == .screenRecording {
                self?.invalidate()
            }
        }
        return AnyCancellable { task.cancel() }
    }

    /// An overlay redraws for a new value without asking for another reading.
    func follow(_ display: CGDirectDisplayID, update: @escaping (MenuBarIconShade?) -> Void) -> AnyCancellable {
        let task = Task { [weak self] in
            let changes = Observations { self?[display] }
            for await shade in changes {
                guard !Task.isCancelled else { return }
                update(shade)
            }
        }
        return AnyCancellable { task.cancel() }
    }

    /// Reserve before suspension. A newer read on the same display always wins.
    func start(on display: CGDirectDisplayID) -> Completion? {
        guard accepts(display) else { return nil }
        serial &+= 1
        outstanding[display] = serial
        return { [weak self, serial] shade in
            guard let self, !Task.isCancelled, outstanding[display] == serial, accepts(display) else { return }
            outstanding[display] = nil
            if values[display] != shade { values[display] = shade }
        }
    }

    /// A display, Space, theme or grant change makes even an in-flight shade stale.
    func invalidate() {
        outstanding.removeAll()
        if !values.isEmpty { values.removeAll() }
    }
}
