//
//  NotchCallMarkerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import NotchModuleTestSupport
import Testing

/// The call marker a module sets around one risky call (S10 plan §10).
@MainActor
@Suite("Call markers")
struct NotchCallMarkerTests {
    private struct Refused: Error {}

    @Test("Around stores the marker before the body runs and clears it after, also when the body throws")
    func aroundBeginsAndEnds() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let marker = recorder.context.callMarker("brightness")
        let seen = marker.around { recorder.markers.open }
        #expect(seen == ["brightness"], "Open while the body ran")
        #expect(recorder.markers.open.isEmpty)
        #expect(throws: Refused.self) { try marker.around { throw Refused() } }
        #expect(recorder.markers.events == [.began("brightness"), .ended("brightness"), .began("brightness"), .ended("brightness")])
    }

    @Test("Start and end span work that isn't one call, from another thread too")
    func startAndEndOffTheMainActor() async throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let marker = recorder.context.callMarker("probe")
        await Task.detached { marker.start() }.value
        #expect(recorder.markers.open == ["probe"])
        await Task.detached { marker.end() }.value
        #expect(recorder.markers.open.isEmpty)
    }

    @Test("A context with no safe mode behind it marks nothing")
    func noneMarksNothing() {
        let ran = NotchCallMarker.none.around { 1 }
        #expect(ran == 1)
    }
}
