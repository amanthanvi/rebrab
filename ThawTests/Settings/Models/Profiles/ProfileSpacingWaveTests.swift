//
//  ProfileSpacingWaveTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// #231, F7: how a profile apply's spacing wave ends on the item manager's settle, driven through the apply's own wave
/// (`ProfileManager.runSpacingWave`) with a scripted spacing engine. An app Standard's assertion leaves out can't
/// re-pair, so the wave doesn't wait for it.
@MainActor
@Suite("A profile's spacing wave under Standard's assertion")
struct ProfileSpacingWaveTests {
    private let suites = ScratchSuites(prefix: "ProfileSpacingWave")

    /// What the manager sees as left out, changed by the scripted wave once it runs.
    @MainActor
    private final class Concealed {
        var now: Set<String>
        init(_ now: Set<String>) {
            self.now = now
        }
    }

    /// A manager whose settles poll nothing (the real host would read the bar and prune the live position store), with
    /// its own store, that sees what concealed holds as what Standard's assertion leaves out.
    private func manager(_ concealed: Concealed) -> MenuBarItemManager {
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.barSettling.attach(.idle)
        manager.concealedLaunchBundleIDs = { concealed.now }
        return manager
    }

    private static func relaunched(_ recovered: Set<String>) -> MenuBarItemSpacingManager.ApplyOutcome {
        .init(didRelaunch: true, recoveredBundleIDs: recovered, failedAppNames: [])
    }

    private static let noOp = MenuBarItemSpacingManager.ApplyOutcome(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: [])

    @Test("A relaunch wave waits only for the relaunched apps the assertion leaves out at neither end")
    func waitsOnlyForAllowedApps() async {
        let concealed = Concealed(["com.example.hidden"])
        let manager = manager(concealed)
        let ended = await ProfileManager.runSpacingWave(
            on: manager, apply: { Self.relaunched(["com.example.one", "com.example.hidden"]) }, onError: { _ in }
        )
        #expect(ended)
        #expect(manager.barSettling.kind == .expectedSet)
        #expect(manager.barSettling.expectedBundleIDs == ["com.example.one"])
    }

    @Test("An app left out at only one end of the wave is still awaited", arguments: [
        (Set<String>(), Set(["com.example.hidden"])),
        (Set(["com.example.hidden"]), Set<String>()),
    ])
    func appConcealedAtOneEndIsAwaited(atStart: Set<String>, atEnd: Set<String>) async {
        let concealed = Concealed(atStart)
        let manager = manager(concealed)
        _ = await ProfileManager.runSpacingWave(
            on: manager,
            apply: {
                concealed.now = atEnd
                return Self.relaunched(["com.example.one", "com.example.hidden"])
            },
            onError: { _ in }
        )
        #expect(manager.barSettling.expectedBundleIDs == ["com.example.one", "com.example.hidden"])
    }

    @Test("A wave whose relaunched apps are all left out starts a wave-end settle that a following no-op wave can't call off")
    func allConcealedSettleOutlivesANoOpWave() async {
        let manager = manager(Concealed(["com.example.hidden"]))
        _ = await ProfileManager.runSpacingWave(on: manager, apply: { Self.relaunched(["com.example.hidden"]) }, onError: { _ in })
        #expect(manager.barSettling.kind == .event, "it waits for a steady, quiet bar")
        #expect(manager.barSettling.expectedBundleIDs.isEmpty)

        // The profile reapply a Displays wave starts: its preflight joins, and its no-op end is refused.
        _ = await ProfileManager.runSpacingWave(on: manager, apply: { Self.noOp }, onError: { _ in })
        #expect(manager.barSettling.isSettling)
        #expect(manager.barSettling.kind == .event)
    }

    @Test("A wave that relaunched nothing, or failed, calls its preflight off and lets the layout run")
    func noOpOrFailureCallsThePreflightOff() async {
        struct Failed: Error {}
        let manager = manager(Concealed([]))
        #expect(await ProfileManager.runSpacingWave(on: manager, apply: { Self.noOp }, onError: { _ in }))
        #expect(!manager.barSettling.isSettling)

        var errors = 0
        #expect(await ProfileManager.runSpacingWave(on: manager, apply: { throw Failed() }, onError: { _ in errors += 1 }))
        #expect(errors == 1)
        #expect(!manager.barSettling.isSettling)
    }

    @Test("A cancelled wave calls its preflight off and skips the layout")
    func cancelledWaveSkipsTheLayout() async {
        let manager = manager(Concealed([]))
        #expect(await !ProfileManager.runSpacingWave(on: manager, apply: { throw CancellationError() }, onError: { _ in }))
        #expect(!manager.barSettling.isSettling)
    }
}
