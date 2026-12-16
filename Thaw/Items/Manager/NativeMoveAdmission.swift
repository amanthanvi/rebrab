//
//  NativeMoveAdmission.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Gives a click on a participant in a native reorder time to finish. Only the position write
/// waits. No event is retained, suppressed or replayed, even while the gesture monitors are paused.
@MainActor
struct NativeMoveAdmission {
    var clickInProgress: () -> Bool
    var now: () -> ContinuousClock.Instant = { .now }
    var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    static let unrestricted = Self(clickInProgress: { false })

    static func protecting(_ items: [MenuBarItem], in appState: AppState?) -> Self {
        guard let appState, appState.settings.thawBar.guardMovingItemClicks, !items.isEmpty else { return .unrestricted }
        let identifiers = Set(items.map(\.uniqueIdentifier))
        return Self(clickInProgress: { [weak appState] in
            guard let appState, appState.settings.thawBar.guardMovingItemClicks,
                  !appState.isDraggingMenuBarItem, !appState.hidEventManager.activeTaps.isStoodDown
            else { return false }
            return overlaps(identifiers, buttons: NSEvent.pressedMouseButtons, modifiers: NSEvent.modifierFlags) {
                guard LiveAccessibilityTrust.isTrusted(), let point = MouseHelpers.locationCoreGraphics else { return nil }
                return appState.hidEventManager.managedItem(appState: appState, at: point)?.uniqueIdentifier
            }
        })
    }

    static func overlaps(_ identifiers: Set<String>, buttons: Int, modifiers: NSEvent.ModifierFlags, hit: () -> String?) -> Bool {
        guard buttons == 1 || buttons == 2, modifiers.isDisjoint(with: [.command, .shift, .option, .control, .function]),
              let pressed = hit()
        else { return false }
        return identifiers.contains(pressed)
    }

    /// A click can start during a fresh walk. After waiting, repeat the original pairing policy
    /// so a positional edit never uses stale geometry. A sustained press cannot veto a saved edit.
    func prepare<T>(_ pair: () async -> T?) async -> T? {
        var deadline: ContinuousClock.Instant?
        while !Task.isCancelled {
            guard let result = await pair(), !Task.isCancelled else { return nil }
            guard clickInProgress() else { return result }
            let stop = deadline ?? now() + .milliseconds(500)
            guard now() < stop else { return result }
            deadline = stop
            repeat {
                do {
                    try await sleep(min(.milliseconds(20), max(.zero, now().duration(to: stop))))
                } catch {
                    return nil
                }
                guard !Task.isCancelled else { return nil }
            } while now() < stop && clickInProgress()
        }
        return nil
    }
}
