//
//  SettingsURIOrdinaryConsent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The ordinary approval dialog that is up or still finishing, and the fence that withdraws it (#414).
///
/// An ordinary Allow writes the sender into the approvals list and lets its request run. A dialog can stay up for a
/// long time, so an Allow can come back after the person turned "Let apps change settings" off, reset every setting or
/// removed the very row it would write. This owner holds the one ordinary attempt from just before its dialog shows
/// until its last write, or until the route it admitted is handed off, so each of those steps can ask whether the
/// attempt is still live. Turning the switch off and Reset advance a wide generation. Remove withdraws only an attempt
/// it overlaps. Ending Menu Bar Access leaves ordinary consent alone: it ends deputy grants only.
@MainActor
final class SettingsURIOrdinaryConsent {
    static let shared = SettingsURIOrdinaryConsent()

    /// One ordinary dialog and what an Allow from it would write.
    struct Attempt: Equatable {
        let id: UUID
        let generation: Int
        /// The identifier an Allow writes into the list and keys both pin maps by.
        let target: String
    }

    /// Advanced by every switch-off (a repeated one too) and by Reset. An attempt from an earlier generation is withdrawn.
    private(set) var generation = 0

    /// The attempt that owns the ordinary slot: its dialog is up, or its Allow is still writing or dispatching.
    private(set) var active: Attempt?

    /// Whether the active attempt has been withdrawn by a Remove it overlaps.
    private var activeWithdrawn = false

    /// For each open dispatch scope (`dispatching`), the attempt that owned the slot when it opened. While one is open, an
    /// attempt begun inside it stays in the slot until the route it admitted has been handed off.
    private var scopes: [UUID?] = []

    /// Claims the slot for a new attempt, or nil when another attempt still owns it. Called only after the gate let the
    /// dialog show, so a refused request leaves the live attempt intact.
    func begin(target: String) -> Attempt? {
        guard active == nil else { return nil }
        let attempt = Attempt(id: UUID(), generation: generation, target: target)
        active = attempt
        activeWithdrawn = false
        return attempt
    }

    /// Whether attempt still owns the slot and nothing has withdrawn it.
    func isLive(_ attempt: Attempt) -> Bool {
        active?.id == attempt.id && !activeWithdrawn && attempt.generation == generation
    }

    /// Releases the slot when attempt is the one holding it. An open dispatch scope keeps it until the scope closes.
    func finish(_ attempt: Attempt) {
        guard scopes.isEmpty else { return }
        release(attempt)
    }

    /// The attempt begun inside the innermost dispatch scope, if any: the route it admitted must pass `isLive`. An
    /// attempt that owned the slot before the scope opened is another request's.
    var answeredInScope: Attempt? {
        guard let entry = scopes.last, let active, active.id != entry else { return nil }
        return active
    }

    /// Runs body, keeping any attempt begun inside it in the slot until body returns, so the route handoff can be
    /// checked with that attempt still owned.
    func dispatching<T>(_ body: () -> T) -> T {
        let owner = active?.id
        scopes.append(owner)
        defer {
            scopes.removeLast()
            if let current = active, current.id != owner {
                release(current)
            }
        }
        return body()
    }

    /// Withdraws every ordinary attempt: the switch turned off (a repeat included) or every setting reset.
    func advance() {
        generation += 1
    }

    /// Withdraws the active attempt when it would write the row a Remove takes out, or a row admission treats as that
    /// row: the list and both pin maps compare identifiers by Swift `String` equality, so an equivalent spelling is the
    /// same family. Another identifier's attempt stays live.
    func withdraw(affectedByRemoving identifier: String) {
        if let active, active.target == identifier {
            activeWithdrawn = true
        }
    }

    private func release(_ attempt: Attempt) {
        guard active?.id == attempt.id else { return }
        active = nil
        activeWithdrawn = false
    }

    /// One dialog's liveness, latched: once its check fails it answers withdrawn for good, so an outside writer turning
    /// the switch off and on again while the dialog is up can't make a withdrawn answer count (#414).
    final class Latch {
        private let check: @MainActor () -> Bool
        private(set) var withdrawn = false

        init(_ check: @escaping @MainActor () -> Bool) {
            self.check = check
        }

        func isLive() -> Bool {
            if !withdrawn, !check() { withdrawn = true }
            return !withdrawn
        }
    }
}
