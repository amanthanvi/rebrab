//
//  NotchFocusQuietTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import Foundation
import Testing
@testable import Thaw

/// "Quiet the notch" follows only the system's Focus filter state (ADR 0016 §2).
@MainActor
@Suite("Quiet the notch")
struct NotchFocusQuietTests {
    private struct ReadFailure: Error {}

    @Test("No active Focus filter is not quiet; another error is a failed read")
    func notFoundIsNotQuiet() async throws {
        #expect(try await NotchFocusQuiet.quiet { throw SetFocusFilterIntentError.notFound } == false)
        #expect(try await NotchFocusQuiet.quiet { true })
        await #expect(throws: ReadFailure.self) { try await NotchFocusQuiet.quiet { throw ReadFailure() } }
    }

    @Test("A change is reported once; a failed read and a read after stop change nothing")
    func changesAreReportedOnlyWhileListening() async {
        let focus = FocusState()
        let quiet = NotchFocusQuiet {
            if focus.fails { throw ReadFailure() }
            return focus.quiets
        }
        var seen: [Bool] = []
        quiet.onChange = { seen.append($0) }
        quiet.start()
        defer { quiet.stop() }

        focus.quiets = true
        await quiet.refresh()
        await quiet.refresh()
        #expect(seen == [true], "reported once")

        focus.fails = true
        await quiet.refresh()
        #expect(quiet.isQuiet, "a failed read keeps the Focus's quiet")

        quiet.stop()
        #expect(!quiet.isQuiet)
        focus.fails = false
        await quiet.refresh()
        #expect(!quiet.isQuiet, "nothing is read in while stopped")
        #expect(seen == [true])
    }

    @Test("The HUDs' state starts unknown, is known only from a fresh read, and a failed read makes it unknown (S10)")
    func stateIsKnownOnlyFromReads() async {
        let focus = FocusState()
        let quiet = NotchFocusQuiet {
            if focus.fails { throw ReadFailure() }
            return focus.quiets
        }
        #expect(quiet.state == .unknown)
        quiet.start()
        defer { quiet.stop() }
        await quiet.refresh()
        #expect(quiet.state == .known(quiet: false))
        focus.quiets = true
        await quiet.refresh()
        #expect(quiet.state == .known(quiet: true))
        focus.fails = true
        await quiet.refresh()
        #expect(quiet.state == .unknown, "Not its last value")
        #expect(quiet.isQuiet, "Activities keep the last value")
        focus.fails = false
        await quiet.refresh()
        #expect(quiet.state == .known(quiet: true))
        quiet.stop()
        #expect(quiet.state == .unknown)
    }

    @Test("A Focus filter notification makes the state unknown at once, until its read answers")
    func notificationMakesItUnknown() async {
        let focus = FocusState()
        let quiet = NotchFocusQuiet { focus.quiets }
        quiet.start()
        defer { quiet.stop() }
        await quiet.refresh()
        #expect(quiet.state == .known(quiet: false))
        quiet.focusSignalled()
        #expect(quiet.state == .unknown)
        focus.quiets = true
        await quiet.refresh()
        #expect(quiet.state == .known(quiet: true))
    }

    @Test("A confirming read keeps a matching state; a differing answer makes it unknown, then a fresh read settles it")
    func confirmingRead() async {
        let focus = FocusState()
        let quiet = NotchFocusQuiet {
            if focus.fails { throw ReadFailure() }
            return focus.quiets
        }
        var seen: [Bool] = []
        quiet.onChange = { seen.append($0) }
        quiet.start()
        defer { quiet.stop() }
        await quiet.refresh()
        await quiet.confirm()
        #expect(quiet.state == .known(quiet: false))
        // The Focus changed with no notification.
        focus.quiets = true
        await quiet.confirm()
        #expect(quiet.state == .known(quiet: true), "Settled by the fresh read after it went unknown")
        #expect(seen == [true])
        focus.fails = true
        await quiet.confirm()
        #expect(quiet.state == .unknown)
    }

    @Test("The Focus filter's switch is off by default")
    func theFilterDefaultsToNotQuiet() {
        #expect(!ThawFocusFilter().quietsNotch)
    }
}
