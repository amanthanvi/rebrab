//
//  SpaceEventCountsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

#if DEBUG
    @testable import MenuBarModel
    import Testing

    struct SpaceEventCountsTests {
        private let start = ContinuousClock.now

        @Test("The first event at five minutes completes one count per registered id, including zeros")
        func firstSummary() {
            var counts = SpaceEventCounts()
            #expect(counts.record(1329, at: start) == nil)
            #expect(counts.record(1401, at: start) == nil)
            #expect(counts.record(1329, at: start + .seconds(1)) == nil)
            #expect(counts.record(828, at: start + .seconds(300) - .nanoseconds(1)) == nil)

            let summary = counts.record(818, at: start + .seconds(300))
            #expect(summary?.logToken == "seconds=300 1329=2 1401=1 818=1 828=1 1322=0")
        }

        @Test("Unknown ids neither start nor end an interval, and a long gap produces just one summary")
        func quietInterval() {
            var counts = SpaceEventCounts()
            #expect(counts.record(0, at: start) == nil)
            #expect(counts.record(1322, at: start + .seconds(400)) == nil)
            #expect(counts.record(9999, at: start + .seconds(700)) == nil)

            let next = start + .seconds(1330)
            let summary = counts.record(1322, at: next)
            #expect(summary?.logToken == "seconds=930 1329=0 1401=0 818=0 828=0 1322=2")
            #expect(counts.record(1401, at: next) == nil)
            #expect(counts.record(1401, at: next + .seconds(299)) == nil)
            let following = counts.record(828, at: next + .seconds(300))
            #expect(following?.logToken == "seconds=300 1329=0 1401=2 818=0 828=1 1322=0")
        }
    }
#endif
