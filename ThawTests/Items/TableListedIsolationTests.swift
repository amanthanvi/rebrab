//
//  TableListedIsolationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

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
}
