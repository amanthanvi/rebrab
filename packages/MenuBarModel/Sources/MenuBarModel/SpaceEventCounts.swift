//
//  SpaceEventCounts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

#if DEBUG
    /// Keeps notification ids separate even when the Space change feed maps them to the same event.
    struct SpaceEventCounts {
        private static let eventIDs = WindowServerSpaceEvent.registeredEventIDs
        private var counts = Array(repeating: 0, count: eventIDs.count)
        private var startedAt: ContinuousClock.Instant?

        struct Summary {
            let elapsed: Duration
            let counts: [Int]

            /// Only elapsed seconds, registered notification ids and their counts enter the public log.
            var logToken: String {
                let byID = zip(eventIDs, counts).map { "\($0)=\($1)" }.joined(separator: " ")
                return "seconds=\(elapsed.components.seconds) \(byID)"
            }
        }

        /// The first event at least five minutes later completes the interval, even if the server was quiet for much longer.
        mutating func record(_ eventID: UInt32, at now: ContinuousClock.Instant) -> Summary? {
            guard let index = Self.eventIDs.firstIndex(of: eventID) else { return nil }
            counts[index] += 1
            guard let startedAt else {
                self.startedAt = now
                return nil
            }
            let elapsed = now - startedAt
            guard elapsed >= .seconds(300) else { return nil }
            let summary = Summary(elapsed: elapsed, counts: counts)
            self = Self(startedAt: now)
            return summary
        }
    }
#endif
