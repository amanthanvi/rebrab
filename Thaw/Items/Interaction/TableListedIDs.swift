//
//  TableListedIDs.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Synchronization

/// What the last walk listed only from the order table or Control Center's list, by window ID with the frame it listed
/// them at, and those of switched-off apps (`MenuBarItemAXProvider.tableListedWindowIDs`). One store per process; every walk
/// writes it, and `listedOnly(in:)` and the backend's cache signature read it.
///
/// **Debug builds can scope it to a task** (`$scoped`): inside `TableListedIDs.$scoped.withValue(TableListedIDs())` the
/// task and the tasks it starts read and write that store instead. A test that seeds what the walk listed needs it, since a
/// real walk in another test writes the process's store whenever it finishes, between the test's seed and its reads (#448).
nonisolated final class TableListedIDs: Sendable {
    typealias Value = (listed: [CGWindowID: CGRect], switchedOff: Set<CGWindowID>)

    private let storage = Mutex<Value>(([:], []))

    #if DEBUG
    @TaskLocal static var scoped: TableListedIDs?
    #endif

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        #if DEBUG
        if let scoped = Self.scoped, scoped !== self { return scoped.withLock(body) }
        #endif
        return storage.withLock { value in body(&value) }
    }
}
