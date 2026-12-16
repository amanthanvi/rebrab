//
//  Hotkey.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Observation
import ThawUI

// MARK: - Hotkey

/// Triggers actions from system-wide key-up or key-down events.
@MainActor
@Observable
final class Hotkey {
    fileprivate static nonisolated let diagLog = DiagLog(category: "Hotkey")
    var keyCombination: KeyCombination? {
        didSet {
            refreshRegistration()
            keyCombinationDidChange?()
        }
    }

    /// Runs after the new keyCombination is stored and the listener is updated, allowing owners to persist changes.
    @ObservationIgnored
    var keyCombinationDidChange: (() -> Void)?

    private weak var appState: AppState?

    /// Manages the lifetime of the hotkey observation.
    private var listener: Listener?

    /// A section off the bar stays off when a profile changes its saved shortcut.
    @ObservationIgnored
    private var isDisabled = false

    let action: HotkeyAction

    /// Where this hotkey is saved, so a recording can tell its own binding from another's (HotkeyConflicts). A
    /// built-in action is its own owner; a profile, item or notch hotkey is given one where it is made.
    let owner: HotkeyOwner?

    /// The binding that held the combination last recorded here, which was refused. Cleared by the next recording.
    private(set) var refusedFor: HotkeyOwner?

    /// Whether a recorder is listening for this hotkey's new combination.
    private(set) var isRecording = false

    /// Set in the settings process, which registers nothing: whether the app could claim the combination.
    var isEnabledInApp: Bool?

    /// Whether the app tried to claim the combination and couldn't, or lost it when macOS refused it back after a menu
    /// (#334). A hotkey switched off on purpose, such as a section's while its item is off the bar, isn't failed.
    private(set) var registrationFailed = false

    /// Hears a recorder start or stop listening, so the settings process can have the app stand the hotkey down.
    @ObservationIgnored
    var recordingDidChange: ((Bool) -> Void)?

    var isEnabled: Bool {
        isEnabledInApp ?? (listener != nil)
    }

    init(action: HotkeyAction, keyCombination: KeyCombination? = nil, owner: HotkeyOwner? = nil) {
        self.action = action
        self.owner = owner ?? (HotkeyAction.settingsActions.contains(action) ? HotkeyOwner(kind: .action, id: action.rawValue) : nil)
        self.keyCombination = keyCombination
    }

    /// Takes a combination a recorder captured, unless another saved shortcut already holds it: then nothing changes
    /// or is saved, and refusedFor names that shortcut. Clearing always goes through. saved defaults to the four stores.
    @discardableResult
    func record(_ combination: KeyCombination?, saved: [HotkeyOwner: KeyCombination]? = nil) -> Bool {
        let holder = HotkeyConflicts.owner(holding: combination, otherThan: owner, in: saved ?? HotkeyConflicts.saved())
        // Without an owner, its own combination recorded again is the only binding known to be its own.
        if let holder, owner != nil || combination != keyCombination {
            refusedFor = holder
            return false
        }
        refusedFor = nil
        keyCombination = combination
        return true
    }

    /// The other shortcut that holds this one's combination when this one couldn't claim it: a conflict saved
    /// before HK-017, or by a profile. Nil while it is registered, recording or has no combination.
    func savedConflict(saved: [HotkeyOwner: KeyCombination]? = nil) -> HotkeyOwner? {
        guard let keyCombination, !isEnabled, !isRecording else { return nil }
        return HotkeyConflicts.owner(holding: keyCombination, otherThan: owner, in: saved ?? HotkeyConflicts.saved())
    }

    /// Whether a saved shortcut doesn't work: the app couldn't claim it, or lost it after a menu. The settings process
    /// can only tell that the app doesn't hold it. Never while recording or with no combination.
    var isInactive: Bool {
        guard keyCombination != nil, !isRecording else { return false }
        return isEnabledInApp.map { !$0 } ?? registrationFailed
    }

    func performSetup(with appState: AppState) {
        self.appState = appState
        enable()
    }

    func enable() {
        isDisabled = false
        refreshRegistration()
    }

    private func refreshRegistration() {
        releaseRegistration()
        guard !isDisabled, !isRecording else { return }
        listener = Listener(hotkey: self, eventKind: .keyDown)
        registrationFailed = listener == nil && appState != nil && keyCombination != nil
    }

    func disable() {
        isDisabled = true
        releaseRegistration()
    }

    /// Give up a chord for reassignment without changing the saved shortcut or the owner's enabled state.
    func releaseRegistration() {
        listener?.invalidate()
        listener = nil
        registrationFailed = false
    }

    /// The registry gave the combination up: it was released for a menu and macOS refused it back. The listener has
    /// nothing left to unregister.
    fileprivate func registrationDropped() {
        listener?.forget()
        listener = nil
        registrationFailed = true
    }

    /// Stands the hotkey down while its recorder listens, so the combination being replaced can't fire.
    func setRecording(_ isRecording: Bool) {
        self.isRecording = isRecording
        if isRecording {
            refusedFor = nil
        }
        refreshRegistration()
        recordingDidChange?(isRecording)
    }
}

// MARK: - Hotkey Listener

extension Hotkey {
    /// An object that manages the lifetime of a hotkey observation.
    private final class Listener {
        private weak var registry: (any HotkeyRegistering)?
        private var id: UInt32?

        @MainActor
        init?(hotkey: Hotkey, eventKind: HotkeyRegistry.EventKind) {
            guard
                let appState = hotkey.appState,
                hotkey.keyCombination != nil
            else {
                return nil
            }
            let registry = appState.settings.hotkeys.registry
            let id = registry.register(hotkey: hotkey, eventKind: eventKind) { [weak hotkey, weak appState] in
                guard let hotkey, let appState else {
                    return
                }
                if hotkey.action == .profileApply {
                    guard appState.profileManager.layoutTask == nil else { return }
                    let key = ObjectIdentifier(hotkey)
                    if let profileID = appState.profileManager.hotkeyProfileMap[key],
                       profileID != appState.profileManager.activeProfileID
                    {
                        let profileManager = appState.profileManager
                        Task {
                            // Report failures so the hotkey does not appear unresponsive.
                            do {
                                try profileManager.switchToProfile(id: profileID, on: appState, origin: .manual(.hotkey))
                            } catch {
                                Hotkey.diagLog.error("Could not apply profile \(profileID) from a hotkey: \(error)")
                                NSAlert(error: error).runModal()
                            }
                        }
                    }
                } else if hotkey.action == .notchModuleAction {
                    appState.notchSuite.performHotkey(hotkey)
                } else if hotkey.action == .openMenuBarItem {
                    let key = ObjectIdentifier(hotkey)
                    if let identifier = appState.menuBarManager.hotkeyItemMap[key] {
                        appState.menuBarManager.openItem(withIdentifier: identifier)
                    }
                } else {
                    hotkey.action.perform(appState: appState)
                }
            }
            guard let id else {
                return nil
            }
            registry.whenDropped(id) { [weak hotkey] in
                hotkey?.registrationDropped()
            }
            self.registry = registry
            self.id = id
        }

        isolated deinit {
            invalidate()
        }

        /// The registry already discarded the binding.
        func forget() {
            id = nil
        }

        func invalidate() {
            guard let id else {
                return
            }
            guard let registry else {
                Hotkey.diagLog.error("Error invalidating hotkey: missing HotkeyRegistry")
                return
            }
            defer {
                self.id = nil
            }
            registry.unregister(id)
        }
    }
}

// MARK: Hotkey: Equatable

extension Hotkey: @MainActor Equatable {
    static func == (lhs: Hotkey, rhs: Hotkey) -> Bool {
        lhs.keyCombination == rhs.keyCombination &&
            lhs.action == rhs.action
    }
}

// MARK: Hotkey: Hashable

extension Hotkey: @MainActor Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCombination)
        hasher.combine(action)
    }
}
