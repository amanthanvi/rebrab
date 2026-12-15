//
//  Fixtures.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore

/// Shared builders for the NotchCore tests.
enum Fixture {
    /// A fixed clock reading, so no test depends on the wall clock.
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func activity(
        _ module: ModuleID,
        _ key: String = "a",
        priority: Int = 0,
        interruption: InterruptionLevel = .active,
        lanes: [ActivityLane] = [.trailing],
        coexistence: ActivityCoexistence = .cooperative,
        createdAt: Date = now,
        expiresAt: Date? = nil
    ) -> Activity {
        Activity(
            id: ActivityID(module: module, key: key),
            priority: priority,
            interruption: interruption,
            lanes: lanes,
            coexistence: coexistence,
            createdAt: createdAt,
            expiresAt: expiresAt
        )
    }

    static func id(_ module: ModuleID, _ key: String = "a") -> ActivityID {
        ActivityID(module: module, key: key)
    }

    static func inputs(isQuiet: Bool = false, moduleOrder: [ModuleID] = [], at date: Date = now) -> ArbitrationInputs {
        ArbitrationInputs(now: date, isQuiet: isQuiet, moduleOrder: moduleOrder)
    }
}

/// A seeded generator, so shuffles are random-looking but repeatable.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
