//
//  DefaultsChangesOnMainQueueTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import os
import Testing
@testable import Thaw

/// UserDefaults posts its change notification on the writing thread; the app's main-actor subscribers take it through
/// `UserDefaults.changesOnMainQueue`, which must hand it over on the main thread. The closures here are `@Sendable`, so
/// they carry no isolation of their own: without the hop the test fails, where a main-actor subscriber would trap.
nonisolated struct DefaultsChangesOnMainQueueTests {
    @Test("A write from another thread reaches the subscriber on the main thread")
    func backgroundWriteArrivesOnMain() async throws {
        let name = "com.amanthanvi.rebrab-test.changes-on-main.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // UserDefaults is thread-safe but not marked Sendable: the filter matches it by identity, and the write from
        // another thread goes through an unchecked reference.
        let written = ObjectIdentifier(defaults)
        nonisolated(unsafe) let writer = defaults
        let deliveries = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let subscription = UserDefaults.changesOnMainQueue
            .filter { @Sendable notification in (notification.object as AnyObject?).map(ObjectIdentifier.init) == written }
            .sink { @Sendable _ in
                let onMain = Thread.isMainThread
                deliveries.withLock { $0.append(onMain) }
            }
        await Task.detached { writer.set(1, forKey: "written") }.value
        for _ in 0 ..< 300 where deliveries.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        subscription.cancel()
        #expect(deliveries.withLock { $0 } == [true], "the change arrived once, on the main thread")
    }
}
