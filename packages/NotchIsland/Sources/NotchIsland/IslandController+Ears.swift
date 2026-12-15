//
//  IslandController+Ears.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// The left ear's menu-frame rechecks and the Surfaces the arbiter places on (ADR 0016 §1).
extension IslandController {
    /// Whether any Island is a Floating Capsule, whose room follows the status items.
    public var hasCapsule: Bool {
        units.values.contains { $0.screen.isCapsule }
    }

    /// Whether anything drawn depends on where the status items are: a capsule's room, or a
    /// drawn right ear, which stops short of the first item.
    public var followsItems: Bool {
        units.values.contains { unit in
            unit.screen.isCapsule ? unit.visibility == .shown : unit.appliedState.drawsPanel && unit.model.trailing != nil
        }
    }

    /// The pointer entered a drawn left ear: the menus may have grown under it since the last read.
    func leftEarEntered(_ unit: IslandUnit) {
        onMenuFrameRecheck?(unit.screen.screen)
    }

    func publishSurfacesIfChanged() {
        let latest = surfaces
        guard latest != lastSurfaces else { return }
        lastSurfaces = latest
        hudState.generation += 1
        onSurfacesChange?()
    }

    /// A 60 s refresh with 10 s of tolerance and a left-mouse-up monitor re-read the menus
    /// for drawn left ears and capsules, including a chosen capsule crowded out of a shown bar.
    /// Their wakeups count in the shell's energy share (ADR 0016 §8). As they start, the frame is
    /// read once more, since an ear that starts drawing long after the last settle may sit beside
    /// menus that have grown since.
    func updateLeftEarRefresh() {
        guard continuesRefresh else { return }
        let drawing = units.values.contains(where: \.needsMenuFrameBackstops)
            || waitingCapsuleScreens().contains { visibility($0) == .shown }
        guard continuesRefresh, drawing != (leftEarRefreshTask != nil) else { return }
        guard drawing else {
            stopLeftEarRefresh()
            return
        }
        leftEarRefreshTask = Task { [weak self] in
            // The first read runs here, after the change that started the backstops has
            // finished, never inside it: a read can refresh the screens. Backstops stopped in the
            // same turn read nothing.
            guard !Task.isCancelled else { return }
            self?.recheckLeftEars()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.recheckLeftEars()
            }
        }
        let handler: () -> Void = { [weak self] in
            Task { @MainActor in self?.scheduleLeftEarClickRecheck() }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { _ in handler() }) {
            leftEarClickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp, handler: { event in
            handler()
            return event
        }) {
            leftEarClickMonitors.append(local)
        }
    }

    /// Clicks come in bursts; one re-read 50 ms after the last, as the overlay debounces.
    private func scheduleLeftEarClickRecheck() {
        guard isRunning, leftEarRefreshTask != nil else { return }
        leftEarClickTask?.cancel()
        leftEarClickTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self, isRunning, leftEarRefreshTask != nil else { return }
            recheckLeftEars()
        }
    }

    /// Re-reads menu frames for the units still beside the menus and capsules waiting for room.
    func recheckLeftEars() {
        guard isRunning else { return }
        let currentUnits = units
        recheckWaitingCapsuleMenus()
        for (id, unit) in currentUnits where units[id] === unit && unit.needsMenuFrameBackstops {
            onMenuFrameRecheck?(unit.screen.screen)
        }
    }

    /// Re-reads the menu frames of waiting capsules whose bars are currently shown.
    public func recheckWaitingCapsuleMenus() {
        for screen in waitingCapsuleScreens() {
            guard continuesRefresh else { return }
            guard visibility(screen) == .shown, continuesRefresh,
                  waitingCapsuleScreens().contains(screen),
                  !units.values.contains(where: { $0.screen.screen == screen }) else { continue }
            onMenuFrameRecheck?(screen)
        }
    }

    func stopLeftEarRefresh() {
        leftEarRefreshTask?.cancel()
        leftEarRefreshTask = nil
        leftEarClickTask?.cancel()
        leftEarClickTask = nil
        leftEarClickMonitors.forEach(NSEvent.removeMonitor)
        leftEarClickMonitors.removeAll()
    }

    func panelWillShow(orderIn: UUID, drawing modules: [ModuleID]) {
        onPanelWillShow?(orderIn, modules)
    }

    func panelDidShow(orderIn: UUID) {
        onPanelDidShow?(orderIn)
    }
}
