//
//  PermissionReadBenchmarkTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import Testing
@testable import Thaw

/// What the permission watch's reads cost (ONB-016), opt-in: `TEST_RUNNER_REBRAB_PERMISSION_BENCH=1`. Both reads are
/// preflight-only. In a `CODE_SIGNING_ALLOWED=NO` run they take the untrusted path, so the numbers are a lower bound.
///
/// - The watch: one tick's pair of reads. Over the budget, the reads move off the main actor.
/// - A capture's ticket checks: since ONB-016 each check reads the Screen Recording preflight once the process has seen it
///   true. A capture checks its ticket about four times in a row (ScreenCapture+Hosting), one capture after another, so
///   the reads are timed in bursts of four, 10 ms apart. Over the budget, the read is cached for at most a second.
@MainActor
@Suite(
    "Permission read benchmark",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["REBRAB_PERMISSION_BENCH"] == "1")
)
struct PermissionReadBenchmarkTests {
    /// The median a tick's pair of reads may take on the main actor.
    static let tickBudget: Duration = .milliseconds(1)
    /// The median one capture's four ticket checks may add.
    static let captureBudget: Duration = .microseconds(500)

    @Test("A tick's two reads stay under their budget")
    func tickReads() {
        let read = PermissionWatch.Read.live
        let clock = ContinuousClock()
        let samples = (0 ..< 1000).map { _ in
            clock.measure {
                _ = read.accessibility()
                _ = read.screenRecordingPreflight()
            }
        }
        let summary = Summary(samples)
        print("permission-bench tick pair: \(summary)")
        #expect(summary.median <= Self.tickBudget)
    }

    @Test("One capture's four ticket checks, at their real rate, stay under their budget")
    func ticketChecks() async throws {
        let clock = ContinuousClock()
        var perCapture: [Duration] = []
        var perCheck: [Duration] = []
        for _ in 0 ..< 250 {
            let checks = (0 ..< 4).map { _ in clock.measure { _ = CGPreflightScreenCaptureAccess() } }
            perCheck += checks
            perCapture.append(checks.reduce(.zero, +))
            try await Task.sleep(for: .milliseconds(10))
        }
        let capture = Summary(perCapture)
        print("permission-bench ticket check: \(Summary(perCheck)); per capture: \(capture)")
        #expect(capture.median <= Self.captureBudget)
    }
}

private struct Summary: CustomStringConvertible {
    let median: Duration
    let p95: Duration
    let max: Duration

    init(_ samples: [Duration]) {
        let sorted = samples.sorted()
        median = sorted[sorted.count / 2]
        p95 = sorted[sorted.count * 95 / 100]
        max = sorted[sorted.count - 1]
    }

    var description: String {
        func us(_ duration: Duration) -> String {
            String(format: "%.1f µs", Double(duration.components.attoseconds) / 1e12 + Double(duration.components.seconds) * 1e6)
        }
        return "median \(us(median)), p95 \(us(p95)), max \(us(max))"
    }
}
