//
//  TestWritePermit.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import Thaw

/// A write permit for tests that write a store directly, without a pass.
/// It comes from a lane of its own, so its hold is always current.
@MainActor
enum TestWritePermit {
    /// The lanes the permits came from, kept so their holds stay valid: a permit whose lane is gone writes nothing.
    private static var lanes: [RepairLane] = []

    static func make(_ work: RepairOrchestrator.Work = .storeHygiene) -> StoreWritePermit {
        let lane = RepairLane()
        lanes.append(lane)
        return StoreWritePermit(lane.enterIfFree(work)!)
    }
}
