//
//  CaptureRefusalTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import MenuBarModel
import Testing

/// `-RebrabNoItemCaptureForTesting`: the switch itself. ThawCapture's tests check that a capture is refused; Bridging's own
/// two gates are a backstop behind ThawCapture's ticket, and the capture scope guard keeps tests from calling Bridging's
/// captures directly.
@Suite("Captures refused for testing", .serialized)
struct CaptureRefusalTests {
    @Test("Off by default: nothing is refused or counted")
    func offByDefault() {
        #expect(!CaptureRefusal.isOn)
        let before = CaptureRefusal.refusedCount
        #expect(!CaptureRefusal.refuses("test"))
        #expect(CaptureRefusal.refusedCount == before)
    }

    @Test("On, a capture is refused and counted")
    func onRefusesAndCounts() {
        CaptureRefusal.$overrideForTesting.withValue(true) {
            let before = CaptureRefusal.refusedCount
            #expect(CaptureRefusal.refuses("test"))
            #expect(CaptureRefusal.refusedCount == before + 1)
        }
    }

    @Test("It is announced only when on, so a launch with the argument says so once the log file is open")
    func announcement() {
        #expect(!CaptureRefusal.announceIfOn())
        CaptureRefusal.$overrideForTesting.withValue(true) {
            #expect(CaptureRefusal.announceIfOn())
        }
    }

    @Test("The running count is logged at 1 and each power of ten, however soon after the last line")
    func countLoggingPowers() {
        for count in [1, 10, 100, 1000] {
            #expect(CaptureRefusal.logsCount(count, sinceLastLine: .milliseconds(1)))
        }
    }

    @Test("Between them, at most once a second: a refusal a second or more after the last line is logged, a sooner one isn't")
    func countLoggingOncePerSecond() {
        for count in [2, 9, 11, 99, 101, 500] {
            #expect(!CaptureRefusal.logsCount(count, sinceLastLine: .milliseconds(999)))
            #expect(CaptureRefusal.logsCount(count, sinceLastLine: .seconds(1)))
            #expect(CaptureRefusal.logsCount(count, sinceLastLine: .seconds(30)))
        }
        #expect(CaptureRefusal.logsCount(3, sinceLastLine: nil), "the first line, whatever the count")
    }
}
