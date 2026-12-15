//
//  TableListedIsolationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import os.lock
import Testing
@testable import Thaw

/// #448: a test that seeds what the last walk listed (`MenuBarItemAXProvider.tableListedWindowIDs`) must not share the
/// process's store with a real walk in another test. Every walk writes it when it finishes (`assembledWithTableListed`), and
/// Swift Testing runs suites concurrently, so a walk landing between a test's seed and its reads emptied what the test read.
/// `TableListedIDs.$scoped` gives a test a store of its own (Debug builds).
@Suite("The table-listed store a test scopes is its own")
struct TableListedIsolationTests {
    private let listed = MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("com.example.isolated"), title: "Item-1", instanceIndex: 0),
        windowID: 7701, ownerPID: 44, sourcePID: 44,
        bounds: CGRect(x: 610, y: 0, width: 30, height: 24), title: "Isolated", isOnScreen: true
    )

    private func seed(_ listed: MenuBarItem) {
        MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0 = ([listed.windowID: listed.bounds], []) }
    }

    private func isListedOnly(_ item: MenuBarItem) -> Bool {
        MenuBarItemAXProvider.listedOnly(in: [item]).listed.contains(item.canonicalIdentifier)
    }

    @Test("A walk writes the process's store, and what it lists replaces what was there")
    func aWalkWritesTheProcessStore() async {
        seed(listed)
        _ = await MenuBarItemAXProvider.assembledWithTableListed([], fresh: [])
        #expect(!isListedOnly(listed), "a walk that lists nothing leaves the store empty: this is what interferes")
    }

    @Test("A walk in another task leaves a scoped store alone")
    func aWalkElsewhereLeavesTheScopedStoreAlone() async {
        await TableListedIDs.$scoped.withValue(TableListedIDs()) {
            seed(listed)
            // A detached task starts without the scope, as another test's walk does.
            await Task.detached { _ = await MenuBarItemAXProvider.assembledWithTableListed([], fresh: []) }.value
            #expect(isListedOnly(listed), "the seed is still there")
        }
    }

    @Test("A walk inside the scope writes the scoped store, so a test can run one")
    func aWalkInsideTheScopeWritesTheScopedStore() async {
        await TableListedIDs.$scoped.withValue(TableListedIDs()) {
            seed(listed)
            _ = await MenuBarItemAXProvider.assembledWithTableListed([], fresh: [])
            #expect(!isListedOnly(listed))
        }
    }

    @Test("A seed survives concurrent walks across many reads: the stress that the unscoped store fails")
    func theSeedSurvivesHammeringWalks() async {
        let stop = OSAllocatedUnfairLock(initialState: false)
        let walkers = (0 ..< 4).map { _ in
            Task.detached {
                while !stop.withLock({ $0 }) {
                    _ = await MenuBarItemAXProvider.assembledWithTableListed([], fresh: [])
                }
            }
        }
        var lost = 0
        await TableListedIDs.$scoped.withValue(TableListedIDs()) {
            for _ in 0 ..< 400 {
                seed(listed)
                await Task.yield()
                if !isListedOnly(listed) { lost += 1 }
            }
        }
        stop.withLock { $0 = true }
        for walker in walkers { await walker.value }
        #expect(lost == 0, "a walk elsewhere emptied the seed \(lost) times in 400 reads")
    }
}
