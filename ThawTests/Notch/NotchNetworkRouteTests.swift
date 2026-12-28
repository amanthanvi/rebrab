//
//  NotchNetworkRouteTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

@MainActor
@Suite("The network going and coming back is told from macOS's own route reports")
struct NotchNetworkRouteTests {
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0 ..< 400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// What a listener is told of these reports, and of one more route after them.
    private func told(_ reports: [Bool], expecting expected: [Bool]) async -> [Bool] {
        let (routes, report) = AsyncStream.makeStream(of: Bool.self)
        var told: [Bool] = []
        let stop = NotchNetworkRoute.observe(routes: routes) { told.append($0) }
        defer { stop() }
        for isUp in reports { report.yield(isUp) }
        await eventually { told.count >= expected.count }
        report.yield(true)
        for _ in 0 ..< 20 { await Task.yield() }
        return told
    }

    @Test("Each loss and each return is told once; a route found at the start and a change between two routes aren't")
    func changes() async {
        let expected = [false, true, false, true]
        #expect(await told([true, true, false, false, true, true, false, true], expecting: expected) == expected)
    }

    @Test("No route at the start is told, and so is the first one after it")
    func downAtTheStart() async {
        #expect(await told([false, true], expecting: [false, true]) == [false, true])
    }

    @Test("Stopping ends the reports, and one already on its way isn't told")
    func stops() async {
        let (routes, report) = AsyncStream.makeStream(of: Bool.self)
        let stop = NotchNetworkRoute.observe(routes: routes) { _ in Issue.record("told after the stop") }
        report.yield(true)
        for _ in 0 ..< 20 { await Task.yield() }
        report.yield(false)
        stop()
        // Once nobody reads the reports, sending one says so.
        func hasEnded() -> Bool {
            if case .terminated = report.yield(true) { true } else { false }
        }
        await eventually(hasEnded)
        #expect(hasEnded())
    }
}
