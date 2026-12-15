//
//  CachedBarReadStampTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SB-011: the engine accepts a cached bar read only if its evidence began after the last invalidation, so the read and its
/// start must come from one lookup. A read that expires while a newer failed read is still valid must not borrow that failure's
/// start (`MechanismPositionStore.cachedOverflowReadStamped`).
@MainActor
@Suite("The cached bar read and its start come from one lookup", .serialized, .scratchDefaults, .timeLimit(.minutes(5)))
struct CachedBarReadStampTests {
    private func store() -> MechanismPositionStore {
        let directory = FileManager.default.temporaryDirectory.appending(path: "CachedBarReadStampTests-\(UUID().uuidString)")
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        return MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
    }

    @Test("With both slots occupied, the slot that answers is the slot that stamps, at every instant across the expiry")
    func theSlotThatAnswersStamps() {
        let store = store()
        let started = ContinuousClock.now
        let failedAt = started + .milliseconds(900)
        store.snapshotCache = (started, MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []), started)
        store.overflowRead.noReadAt = failedAt

        var sawRead = false, sawNoRead = false
        for offset in stride(from: 0, through: 1500, by: 50) {
            guard let cached = store.cachedOverflowReadStamped(at: started + .milliseconds(offset)) else { continue }
            switch cached.read {
            case .read:
                sawRead = true
                #expect(cached.startedAt == started, "the read answers at +\(offset) ms with its own start")
            case .noRead:
                sawNoRead = true
                #expect(cached.startedAt == failedAt, "the failed read answers at +\(offset) ms with its own start")
            }
        }
        #expect(sawRead && sawNoRead, "the sweep crosses the snapshot's expiry with the failure still valid")
        #expect(store.cachedOverflowReadStamped(at: started + .milliseconds(990))?.startedAt == started, "just inside the read's age")
        #expect(store.cachedOverflowReadStamped(at: started + .milliseconds(1000))?.startedAt == failedAt, "the read has just expired")
    }
}
