//
//  SafeModeLedgerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing

@Suite("Safe-mode ledger")
struct SafeModeLedgerTests {
    private typealias Ledger = SafeModeLedger

    /// One launch: the markers that survived it, read by the next launch.
    private func launch(
        _ record: SafeModeRecord,
        survivors: [String],
        stamp: String,
        previous: String?
    ) -> SafeModeVerdict {
        let markers = Dictionary(uniqueKeysWithValues: survivors.map { ($0, stamp) })
        return Ledger.reckon(markers: markers, previousLaunchID: previous, record: record)
    }

    @Test("The rule is two consecutive strikes")
    func constants() {
        #expect(Ledger.strikesToBlame == 2)
        #expect(Ledger.shell == "shell")
    }

    @Test("A marker from the launch that just ended is one strike; two consecutive launches blame the part")
    func twoConsecutiveStrikesBlame() {
        let first = launch(SafeModeRecord(), survivors: ["music"], stamp: "L1", previous: "L1")
        #expect(first.record.strikes == ["music": 1])
        #expect(first.record.blamed.isEmpty)
        #expect(!first.record.isKeptOff("music"))
        #expect(first.newlyBlamed.isEmpty)

        let second = launch(first.record, survivors: ["music"], stamp: "L2", previous: "L2")
        #expect(second.record.strikes == ["music": 2])
        #expect(second.record.blamed == ["music"])
        #expect(second.record.isKeptOff("music"))
        #expect(second.newlyBlamed == ["music"])
        #expect(!second.isShellKeptOff)
    }

    @Test("A marker stamped with an older launch ID gives no strike and clears the count")
    func olderStampNoStrike() {
        let stale = launch(SafeModeRecord(), survivors: ["music"], stamp: "L0", previous: "L1")
        #expect(stale.record.strikes.isEmpty)
        #expect(stale.newlyBlamed.isEmpty)

        let struck = SafeModeRecord(strikes: ["music": 1])
        let staleAfterStrike = launch(struck, survivors: ["music"], stamp: "L0", previous: "L1")
        #expect(staleAfterStrike.record.strikes.isEmpty)
        #expect(staleAfterStrike.record.blamed.isEmpty)
    }

    @Test("With no previous launch ID, no marker strikes")
    func noPreviousLaunchNoStrike() {
        let first = launch(SafeModeRecord(strikes: ["music": 1]), survivors: ["music", "shell"], stamp: "L1", previous: nil)
        #expect(first.record.strikes.isEmpty)
        #expect(first.record.blamed.isEmpty)
        #expect(first.staged.isEmpty)
        #expect(first.newlyBlamed.isEmpty)
    }

    @Test("A clean launch in between resets the strikes, so they must be consecutive")
    func cleanLaunchResets() {
        let crashed = launch(SafeModeRecord(), survivors: ["music"], stamp: "L1", previous: "L1")
        let clean = launch(crashed.record, survivors: [], stamp: "L2", previous: "L2")
        #expect(clean.record.strikes.isEmpty)
        let crashedAgain = launch(clean.record, survivors: ["music"], stamp: "L3", previous: "L3")
        #expect(crashedAgain.record.strikes == ["music": 1])
        #expect(crashedAgain.record.blamed.isEmpty)
        #expect(crashedAgain.newlyBlamed.isEmpty)
    }

    @Test("Only the parts that came through clean lose their strikes")
    func resetIsPerPart() {
        let first = launch(SafeModeRecord(), survivors: ["music", "weather"], stamp: "L1", previous: "L1")
        let second = launch(first.record, survivors: ["music"], stamp: "L2", previous: "L2")
        #expect(second.record.strikes == ["music": 2])
        #expect(second.record.blamed == ["music"])
    }

    @Test("A blamed part stays kept off after a clean launch")
    func blameSurvivesCleanLaunch() {
        let record = SafeModeRecord(strikes: ["music": 2], blamed: ["music"])
        let clean = launch(record, survivors: [], stamp: "L5", previous: "L5")
        #expect(clean.record.blamed == ["music"])
        #expect(clean.record.strikes.isEmpty)
        #expect(clean.newlyBlamed.isEmpty)
    }

    @Test("Surviving module markers stage those modules, sorted, and a surviving start marker strikes the shell")
    func survivorsAreStaged() {
        let verdict = launch(SafeModeRecord(), survivors: ["weather", "shell", "calendar", "music"], stamp: "L1", previous: "L1")
        #expect(verdict.staged == ["calendar", "music", "weather"])
        #expect(verdict.record.strikes == ["calendar": 1, "music": 1, "shell": 1, "weather": 1])
    }

    @Test("Staging leaves out parts that are kept off, including ones blamed now")
    func stagingExcludesKeptOff() {
        let record = SafeModeRecord(strikes: ["music": 1], blamed: ["clipboard"], failedToStart: ["shelf"])
        let verdict = launch(
            record,
            survivors: ["music", "weather", "calendar", "clipboard", "shelf"],
            stamp: "L1",
            previous: "L1"
        )
        #expect(verdict.newlyBlamed == ["music"])
        #expect(verdict.staged == ["calendar", "weather"])
    }

    @Test("A single surviving module is staged alone")
    func singleSurvivor() {
        let alone = launch(SafeModeRecord(), survivors: ["music"], stamp: "L1", previous: "L1")
        #expect(alone.staged == ["music"])
    }

    @Test("A first-show marker keeps its own count; two in a row with no module surviving both keep the shell off")
    func firstShowCountsOnItsOwn() {
        let first = launch(SafeModeRecord(), survivors: [Ledger.firstShow, "music", "weather"], stamp: "L1", previous: "L1")
        #expect(first.record.strikes == [Ledger.firstShow: 1, "music": 1, "weather": 1])
        #expect(first.holdsFirstShow, "The next launch holds its first show until the modules' markers clear")
        #expect(first.staged == ["music", "weather"], "The first-show count never stages the shell")
        // The held launch: the modules cleared their markers before the first show crashed it.
        let second = launch(first.record, survivors: [Ledger.firstShow], stamp: "L2", previous: "L2")
        #expect(second.newlyBlamed == [Ledger.shell])
        #expect(second.isShellKeptOff)
        #expect(!second.record.isKeptOff("music"))
        #expect(!second.holdsFirstShow, "A kept-off shell shows nothing to hold")
    }

    @Test("A first-show marker with no module staged holds nothing")
    func firstShowAloneHoldsNothing() {
        let alone = launch(SafeModeRecord(), survivors: [Ledger.firstShow], stamp: "L1", previous: "L1")
        #expect(alone.record.strikes == [Ledger.firstShow: 1])
        #expect(!alone.holdsFirstShow)
        // Staged modules that are kept off aren't started, so they hold nothing either.
        let keptOff = launch(SafeModeRecord(blamed: ["music"]), survivors: [Ledger.firstShow, "music"], stamp: "L1", previous: "L1")
        #expect(keptOff.staged.isEmpty)
        #expect(!keptOff.holdsFirstShow)
    }

    @Test("A module whose own marker survived both launches takes the blame, not the shell")
    func moduleSurvivingBothTakesTheBlame() {
        var record = SafeModeRecord()
        for stamp in ["L1", "L2"] {
            record = launch(record, survivors: [Ledger.firstShow, "shelf"], stamp: stamp, previous: stamp).record
        }
        #expect(record.blamed == ["shelf"])
        #expect(!record.isKeptOff(Ledger.shell))
    }

    @Test("A module whose marker survived only one of the two launches is never blamed")
    func oneSurvivalNeverBlames() {
        let first = launch(SafeModeRecord(), survivors: [Ledger.firstShow, "music"], stamp: "L1", previous: "L1")
        let second = launch(first.record, survivors: [Ledger.firstShow, "weather"], stamp: "L2", previous: "L2")
        #expect(second.newlyBlamed == [Ledger.shell])
        #expect(!second.record.isKeptOff("music"))
        #expect(!second.record.isKeptOff("weather"))
    }

    @Test("Retrying the shell clears its first-show count too")
    func retryShellClearsFirstShow() {
        let record = SafeModeRecord(strikes: [Ledger.firstShow: 2, Ledger.shell: 1], blamed: [Ledger.shell])
        let retried = Ledger.retry(Ledger.shell, record: record)
        #expect(retried.strikes.isEmpty)
        #expect(!retried.isKeptOff(Ledger.shell))
    }

    @Test("Several parts blamed at once are reported sorted")
    func newlyBlamedSorted() {
        let record = SafeModeRecord(strikes: ["weather": 1, "calendar": 1, "shell": 1])
        let verdict = launch(record, survivors: ["weather", "shell", "calendar"], stamp: "L1", previous: "L1")
        #expect(verdict.newlyBlamed == ["calendar", "shell", "weather"])
    }

    @Test("A blame is reported once")
    func newlyBlamedOnce() {
        let first = launch(SafeModeRecord(), survivors: ["music"], stamp: "L1", previous: "L1")
        let second = launch(first.record, survivors: ["music"], stamp: "L2", previous: "L2")
        #expect(second.newlyBlamed == ["music"])
        // A marker that survives again (the glue shouldn't start it, but a stale write might) isn't re-reported.
        let third = launch(second.record, survivors: ["music"], stamp: "L3", previous: "L3")
        #expect(third.newlyBlamed.isEmpty)
        #expect(third.record.blamed == ["music"])
    }

    @Test("The shell is blamed under the same rule and keeps the suite off")
    func shellSameRule() {
        let first = launch(SafeModeRecord(), survivors: [Ledger.shell], stamp: "L1", previous: "L1")
        #expect(!first.isShellKeptOff)
        #expect(first.staged.isEmpty)

        let second = launch(first.record, survivors: [Ledger.shell], stamp: "L2", previous: "L2")
        #expect(second.isShellKeptOff)
        #expect(second.newlyBlamed == [Ledger.shell])

        let stale = launch(first.record, survivors: [Ledger.shell], stamp: "L1", previous: "L2")
        #expect(!stale.isShellKeptOff)
        #expect(stale.record.strikes.isEmpty)
    }

    @Test("A part whose start threw is kept off at once")
    func startFailedKeepsOff() {
        let record = Ledger.startFailed("weather", record: SafeModeRecord())
        #expect(record.failedToStart == ["weather"])
        #expect(record.isKeptOff("weather"))
        #expect(record.blamed.isEmpty)
        #expect(record.strikes.isEmpty)
        #expect(!record.isKeptOff("music"))

        let shell = Ledger.startFailed(Ledger.shell, record: record)
        let verdict = Ledger.reckon(markers: [:], previousLaunchID: "L1", record: shell)
        #expect(verdict.isShellKeptOff)
        #expect(verdict.record.failedToStart == ["weather", "shell"])
    }

    @Test("Retry clears the blame, the failed start and the strikes for that part only")
    func retryClears() {
        let record = SafeModeRecord(
            strikes: ["music": 2, "weather": 1],
            blamed: ["music", "calendar"],
            failedToStart: ["music", "shelf"]
        )
        let retried = Ledger.retry("music", record: record)
        #expect(!retried.isKeptOff("music"))
        #expect(retried.strikes == ["weather": 1])
        #expect(retried.blamed == ["calendar"])
        #expect(retried.failedToStart == ["shelf"])

        #expect(Ledger.retry("nothing", record: record) == record)
    }

    @Test("A retried part needs two fresh strikes to be blamed again")
    func retryStartsOver() {
        let blamed = SafeModeRecord(strikes: ["music": 2], blamed: ["music"])
        let retried = Ledger.retry("music", record: blamed)
        let first = launch(retried, survivors: ["music"], stamp: "L1", previous: "L1")
        #expect(!first.record.isKeptOff("music"))
        #expect(first.newlyBlamed.isEmpty)
    }

    @Test("The record round-trips through Codable")
    func recordCodable() throws {
        let record = SafeModeRecord(strikes: ["music": 1], blamed: ["shell"], failedToStart: ["weather"])
        let data = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(SafeModeRecord.self, from: data) == record)
    }
}
