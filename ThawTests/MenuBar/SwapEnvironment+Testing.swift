//
//  SwapEnvironment+Testing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import Thaw

extension SwapEnvironment {
    /// A swap that may commit at once on a readable bar with nothing drawn, and whose commit and landing succeed. A test
    /// sets the rest, and says how a commit is verified: SwapEnvironment gives that no default, so neither does this.
    static func inert(
        layout: @escaping @MainActor () -> SwapLayout?,
        verifyCommitted: @escaping @MainActor (SwapSections.TradeBack) -> Bool
    ) -> SwapEnvironment {
        SwapEnvironment(
            layout: layout,
            canHide: { _ in true },
            layoutApplying: { false },
            layoutEditPending: { false },
            barReadable: { true },
            drawn: { _ in [:] },
            drawnOrder: { nil },
            name: { $0 },
            membershipSettled: {},
            enterLane: { { } },
            prepare: { [] },
            commit: { _ in { work in Task { @MainActor in await work() } } },
            verifyCommitted: verifyCommitted,
            applyArrivingOrder: { _ in .done },
            show: { _, _ in }
        )
    }
}
