//
//  ControlCommandObserver.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import AppKit
import Foundation
import MenuBarModel

// For LocalizedStringResource in the HUD confirmations below; no view code here.
import SwiftUI
import ThawUI

/// Receiving end of the ThawControls Control Center bridge.
///
/// The ThawControls appex is sandboxed and Thaw is not. The controls post
/// Darwin notifications, which cross that boundary without any shared
/// entitlement and, unlike a shared defaults write, wake a running process.
/// Commands are one-way and unacknowledged; state travels the other way
/// through ControlStatePublisher. If Thaw is not running, a command has
/// nothing to act on anyway.
///
/// Set up once from AppState and never torn down, so registration
/// deliberately has no matching stop: the observer's lifetime is the app's.
@MainActor
final class ControlCommandObserver {
    /// The commands the controls can send, and what each one runs.
    ///
    /// These strings are duplicated in
    /// targets/ThawControls/ControlCommandNames.swift and the two lists have to stay
    /// in sync. A typo on either side is a silent no-op: Darwin notifications
    /// have no delivery receipt and no subscriber count, so a mismatched name
    /// just vanishes. That file also records why the duplication is deliberate
    /// rather than one constant both targets compile.
    enum Command: String, CaseIterable {
        case toggleHidden = "toggle-hidden"
        case toggleZen = "toggle-zen"

        var notificationName: String {
            "\(Constants.bundleIdentifier).control.\(rawValue)"
        }

        /// The existing action this command forwards to. Same thinness as the
        /// App Intents in ThawActionIntents.swift: a command that needs more
        /// than one line of dispatch belongs in HotkeyAction first.
        var action: HotkeyAction {
            switch self {
            case .toggleHidden: .toggleHiddenSection
            case .toggleZen: .toggleZenMode
            }
        }

        /// The HUD shown immediately when hiding is unavailable and the toggle cannot change anything.
        static let hidingUnavailableConfirmation: (symbol: String, text: LocalizedStringResource) = (
            symbol: "eye.trianglebadge.exclamationmark",
            text: "Hiding unavailable"
        )

        /// The on-screen confirmation for an observed hidden-section transition, or nil when nothing changed.
        ///
        /// A press from Control Center often shows no visible change, since
        /// the panel covers the menu bar, so without a HUD the only check is
        /// pressing again, which undoes it. Only a transition that actually landed
        /// confirms itself, so a cancelled or refused reveal lock never flashes "Items shown".
        static func toggleHiddenConfirmation(wasHidden: Bool, isHiddenNow: Bool) -> (symbol: String, text: LocalizedStringResource)? {
            guard isHiddenNow != wasHidden else { return nil }
            // Two returns, since string extraction misses the second branch of a ternary of tuples.
            if !isHiddenNow {
                return (symbol: "eye", text: "Items shown")
            }
            return (symbol: "eye.slash", text: "Items hidden")
        }
    }

    private let diagLog = DiagLog(category: "ControlCommandObserver")

    private var isObserving = false

    /// Tracks every in-flight reveal-lock command by ID so duplicate presses sharing one prompt keep their real outcome
    /// and deterministic tests can await resolution of all pending commands.
    private static var nextConfirmationID = 0
    private static var pendingConfirmationIDs: Set<Int> = []
    private static var pendingConfirmationWaiters: [(targetIDs: Set<Int>, continuation: CheckedContinuation<Void, Never>)] = []

    func performSetup(with _: AppState) {
        guard !isObserving else { return }
        isObserving = true

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for command in Command.allCases {
            // The callback is a bare C function pointer, so it can capture
            // nothing, not even self. It re-derives the live AppState
            // from the delegate on the main actor instead, exactly as the App
            // Intents do. The observer pointer is only an identity for
            // deregistration in deinit.
            CFNotificationCenterAddObserver(
                center,
                Unmanaged.passUnretained(self).toOpaque(),
                { _, _, name, _, _ in
                    guard let rawName = name?.rawValue as String? else { return }
                    Task { @MainActor in
                        ControlCommandObserver.dispatch(rawName)
                    }
                },
                command.notificationName as CFString,
                nil,
                // The Darwin notify center honours no other suspension
                // behaviour; anything else is ignored.
                .deliverImmediately
            )
        }

        diagLog.debug("registered \(Command.allCases.count) Darwin control commands")
    }

    /// Runs the action a posted notification name stands for.
    ///
    /// Static because the C callback above has no way to hand self back;
    /// unknown names are dropped rather than logged loudly, since the Darwin
    /// center is a global namespace and this process is not the only thing
    /// posting into it. Tests pass the app state, the HUD, and optionally a Zen spy.
    @MainActor
    static func dispatch(
        _ rawName: String,
        appState: AppState? = LiveApp.appState,
        perform: ((HotkeyAction, AppState) -> Void)? = nil,
        showHUD: @escaping @MainActor (String, LocalizedStringResource) -> Void = { RebrabHUD.show(symbol: $0, text: $1) }
    ) {
        guard
            let command = Command.allCases.first(where: { $0.notificationName == rawName }),
            let appState
        else {
            return
        }
        // During Zen a command that would show Hidden shows nothing, and says why (MB-REV-016).
        let wouldOpen = command == .toggleHidden && appState.menuBarManager.section(withName: .hidden)?.isHidden == true
        if ZenTriggerRefusal.refusesNow(.controlCenter(command), wouldOpen: wouldOpen, appState: appState) {
            return showHUD("moon.zzz.fill", "Zen Mode is on")
        }
        switch command {
        case .toggleZen:
            // HotkeyAction shows its own zen HUD, so every entry path gets one capsule, not two.
            if let perform {
                perform(command.action, appState)
            } else {
                command.action.perform(appState: appState)
            }
        case .toggleHidden:
            dispatchToggleHidden(appState: appState, showHUD: showHUD)
        }
    }

    @MainActor
    private static func dispatchToggleHidden(
        appState: AppState,
        showHUD: @escaping @MainActor (String, LocalizedStringResource) -> Void
    ) {
        guard appState.menuBarManager.sectionController.isHidingAvailable else {
            HotkeyAction.toggleHiddenSection.performToggleHiddenSection(appState: appState, onResolved: nil)
            let unavailable = Command.hidingUnavailableConfirmation
            showHUD(unavailable.symbol, unavailable.text)
            return
        }
        guard let section = appState.menuBarManager.section(withName: .hidden) else {
            HotkeyAction.toggleHiddenSection.performToggleHiddenSection(appState: appState, onResolved: nil)
            return
        }

        let wasHidden = section.isHidden
        nextConfirmationID += 1
        let confirmationID = nextConfirmationID
        pendingConfirmationIDs.insert(confirmationID)

        HotkeyAction.toggleHiddenSection.performToggleHiddenSection(appState: appState) { changed in
            finishPendingConfirmation(confirmationID)
            guard changed else { return }
            if let confirmation = Command.toggleHiddenConfirmation(wasHidden: wasHidden, isHiddenNow: section.isHidden) {
                showHUD(confirmation.symbol, confirmation.text)
            }
        }
    }

    @MainActor
    private static func finishPendingConfirmation(_ id: Int) {
        pendingConfirmationIDs.remove(id)
        var remaining: [(targetIDs: Set<Int>, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in pendingConfirmationWaiters {
            if waiter.targetIDs.isDisjoint(with: pendingConfirmationIDs) {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        pendingConfirmationWaiters = remaining
    }

    /// Awaits the reveal-lock HUD confirmations that were pending when called; for deterministic unit tests.
    @MainActor
    static func waitForPendingConfirmation() async {
        let targetIDs = pendingConfirmationIDs
        guard !targetIDs.isEmpty else { return }
        await withCheckedContinuation { continuation in
            if targetIDs.isDisjoint(with: pendingConfirmationIDs) {
                continuation.resume()
            } else {
                pendingConfirmationWaiters.append((targetIDs: targetIDs, continuation: continuation))
            }
        }
    }

    /// Clears pending test confirmation state so an early test failure cannot stall later tests.
    @MainActor
    static func resetPendingConfirmationsForTesting() {
        pendingConfirmationIDs.removeAll()
        let waiters = pendingConfirmationWaiters
        pendingConfirmationWaiters = []
        waiters.forEach { $0.continuation.resume() }
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque()
        )
    }
}
