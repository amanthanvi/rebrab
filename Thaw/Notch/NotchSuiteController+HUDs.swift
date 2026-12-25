//
//  NotchSuiteController+HUDs.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import CoreGraphics
import Foundation
import MenuBarModel
import NotchAudio
import NotchCore

extension NotchSuiteController {
    /// The HUDs' active display: the strict lookup; tests name a display instead.
    static var hudDisplayLookup: @Sendable () -> CGDirectDisplayID? = { strictActiveMenuBarDisplay() }

    /// The app's half of the HUDs' admission (S10 plan §4): the Island's answer, the arbiter's
    /// placements, Quiet the notch's tri-state and the strict active display.
    func makeHUDHost() -> HUDHost {
        HUDHost(
            islandAdmission: { [weak self] display in
                self?.island?.hudAdmission(on: display) ?? .refused(.noTarget)
            },
            isPlaced: { [weak self] id, surface in
                self?.store.arbitration.placements.contains { $0.activity == id && $0.surface == surface } ?? false
            },
            quietState: { [weak self] in
                guard let self, case let .known(quiet) = focusQuiet.state else { return nil }
                return quiet
            },
            confirmQuiet: { [weak self] in
                guard let self else { return }
                Task { await focusQuiet.confirm() }
            },
            activeDisplay: Self.hudDisplayLookup,
            observeAdmissionInputs: { [weak self] handler in
                let id = UUID()
                self?.hudInputHandlers[id] = handler
                return { [weak self] in self?.hudInputHandlers[id] = nil }
            }
        )
    }

    /// The display with the active menu bar, or nil when the window server can't name one or names a
    /// display no longer attached. Unlike `Bridging.getActiveMenuBarDisplayID()` it never falls back
    /// to the main display: the HUDs show only where the user is working, and otherwise the key goes
    /// to macOS (S10 plan §4). Safe to call from any thread.
    nonisolated static func strictActiveMenuBarDisplay() -> CGDirectDisplayID? {
        strictActiveMenuBarDisplay(
            identifier: cgsCopyActiveMenuBarDisplayIdentifier(cgsMainConnectionID())?.takeRetainedValue() as String?,
            displays: Bridging.activeDisplayIDs(),
            uuid: { Bridging.getDisplayUUIDString(for: $0) }
        )
    }

    /// The lookup's rule, with its inputs given: no identifier, an identifier no attached display has,
    /// or one more than one display answers to, is no display.
    nonisolated static func strictActiveMenuBarDisplay(
        identifier: String?,
        displays: [CGDirectDisplayID],
        uuid: (CGDirectDisplayID) -> String?
    ) -> CGDirectDisplayID? {
        guard let identifier else { return nil }
        let matches = displays.filter { uuid($0)?.caseInsensitiveCompare(identifier) == .orderedSame }
        return matches.count == 1 ? matches.first : nil
    }

    /// The HUDs' earliest signals (S10 plan §4): a Space switch, before any debounce, and a screen
    /// change, before its debounce, mark the Island's visibility unknown at once; a tray phase change,
    /// `.opening` included, counts too.
    func observeHUDSignals(_ appState: AppState) {
        island?.onTrayPhaseChange = { [weak self] in self?.hudInputsChanged(.invalidate) }
        // From the raw active-Space notification, before the stream's hop and before coalescing, which
        // can drop an early full-screen signal that still names the previous Space (council r3 #5); and
        // synchronously where SpaceChanges admits a switch, for a feed with no raw hook. Only a switch of
        // the active Space: a change to the Space list (a window or Space added) doesn't move the bar,
        // and the HUD's own panel can cause one.
        let stopRaw = appState.spaceChanges.observeRawActiveSpace { [weak self] in self?.hudSpaceOrScreenChanged() }
        let stopSpaces = appState.spaceChanges.observeImmediately { [weak self] change in
            if case .activeSpace = change { self?.hudSpaceOrScreenChanged() }
        }
        AnyCancellable {
            stopRaw()
            stopSpaces()
        }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.hudSpaceOrScreenChanged() }
            .store(in: &cancellables)
    }

    /// A raw Space or screen signal: the Island's visibility is unknown at once, and the HUDs'
    /// admission with it, until the Island's last recheck re-arms it.
    func hudSpaceOrScreenChanged() {
        island?.scheduleVisibilityRechecks()
        hudInputsChanged(.invalidate)
    }

    /// Quick Search and the Rebrab Bar each close the tray on their screen when they open
    /// (ADR 0016 §1); both open on the pointer's screen. Either way the HUDs' admission changes.
    func observePanels(_ navigation: AppNavigationState) {
        observers.append(Task { [weak self] in
            for await opened in Observations({ navigation.isSearchPresented || navigation.isThawBarPresented }) {
                self?.hudInputsChanged(.invalidate)
                if opened { self?.island?.closeTray(on: NSScreen.screenWithMouse) }
            }
        })
    }

    /// Whether a module may ask for a permission: inside its fixed bound, or, for a module without
    /// one, its declaration at start, and inside its live declaration too. Either way a permission
    /// withdrawn from the declaration can't be asked for.
    nonisolated static func mayRequest(_ permission: NotchPermission, bound: [NotchPermission]?, atStart: [NotchPermission], live: [NotchPermission]) -> Bool {
        (bound ?? atStart).contains(permission) && live.contains(permission)
    }

    /// One of the HUDs' admission inputs changed: the Island's state or Surfaces, Quick Search or
    /// the Rebrab Bar, or Quiet the notch.
    func hudInputsChanged(_ kind: HUDInputKind) {
        for handler in hudInputHandlers.values { handler(kind) }
        artworkLookup?.update()
    }
}
