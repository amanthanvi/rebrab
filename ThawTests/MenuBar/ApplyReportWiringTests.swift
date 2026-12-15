//
//  ApplyReportWiringTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Council round 3 on #33, 5: a restore's count comes from the writer through a task local (LayoutApplyReport), so
/// the writer must record into it, and only for the task it runs in.
extension UnnamedItemOrderTests {
    @Test("The store's write records the keys it changed in the running apply's report, and a write from another task doesn't")
    func theWriterRecordsIntoTheApplysReport() async throws {
        let (store, _, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let report = LayoutApplyReport()
        let written = LayoutApplyReport.$current.withValue(report) {
            step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock])
        }
        #expect(written == [Self.item0])
        #expect(report.writtenKeys == [Self.item0])

        // Another task (one that doesn't inherit the report) writes, on a store of its own: the report doesn't hear of it.
        let (fresh, _, freshDirectory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: freshDirectory) }
        let other = LayoutApplyReport()
        try await LayoutApplyReport.$current.withValue(other) {
            let elsewhere = await Task.detached { @MainActor in
                self.step(b0, store: fresh, order: [w, b1, b0, clock], live: [w, b0, b1, clock])
            }.value
            #expect(elsewhere == [Self.item0], "the detached write ran")
            try #require(LayoutApplyReport.current === other)
        }
        #expect(other.writtenKeys.isEmpty)
    }
}
