//
//  ZenRefusalHUD.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The "Zen Mode is on" HUD a refused menu bar deputy request shows (MB-REV-016b), at most once per sender in each
/// `interval`, so a program that repeats a request can't keep it on screen. Repeats are logged at debug level only.
@MainActor
final class ZenRefusalHUD {
    static let shared = ZenRefusalHUD()

    /// The shortest time between two HUDs for one sender.
    static let interval: Duration = .seconds(10)

    /// A sender as the approvals pin it: its identifier, team and code hash.
    private struct Key: Hashable {
        let bundleIdentifier: String
        let teamIdentifier: String?
        let codeHash: String?
    }

    private let now: () -> ContinuousClock.Instant
    private let present: () -> Void
    private var lastShown: [Key: ContinuousClock.Instant] = [:]

    init(
        now: @escaping () -> ContinuousClock.Instant = { .now },
        present: @escaping () -> Void = { RebrabHUD.show(symbol: "moon.zzz.fill", text: "Zen Mode is on") }
    ) {
        self.now = now
        self.present = present
    }

    /// Shows the HUD for sender's refused request unless one was shown for it in the last `interval`. Returns whether
    /// it showed.
    @discardableResult
    func show(for sender: SettingsURISender?) -> Bool {
        let key = Key(
            bundleIdentifier: sender?.bundleIdentifier ?? "",
            teamIdentifier: sender?.teamIdentifier,
            codeHash: sender?.codeHash
        )
        let current = now()
        lastShown = lastShown.filter { current - $0.value < Self.interval }
        guard lastShown[key] == nil else {
            Self.log.debug("Zen refusal HUD: not shown again for the same sender within 10 s")
            return false
        }
        lastShown[key] = current
        present()
        return true
    }

    private static let log = DiagLog(category: "Zen")
}
