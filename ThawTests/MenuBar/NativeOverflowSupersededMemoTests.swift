//
//  NativeOverflowSupersededMemoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// #306: a probe memo that a newer bar read of the display disagrees with is no answer, while no cached read answers for
/// the display (NativeOverflowSignals.probeAnswer). In the round-two suite, which is serialized, since the controller's warm
/// interval is shared.
extension NativeOverflowRoundTwoTests {
    /// What the look's seams answer, which a test changes between looks, and what they saw.
    @MainActor
    final class MemoSignals {
        var read: MechanismPositionStore.CachedBarRead?
        var memo: NativeOverflowSignals.Memo?
        var lastRead: NativeOverflowSignals.StampedRead?
        /// Looks, counted by their read of the cache.
        var looks = 0
        var warms = 0
        /// What a warm does besides counting. A real warm reads the bar and walks: warmsFresh(_:) says so.
        var onWarm: (@MainActor (MemoSignals) -> Void)?

        /// A warm that leaves a fresh read of snapshot in the cache and a fresh memo of reading, as a real warm does.
        func warmsFresh(_ snapshot: MenuBarSnapshot, memo reading: NativeOverflowReading) {
            onWarm = { signals in
                signals.read = .read(snapshot)
                signals.memo = (reading, .now)
            }
        }
    }

    private func withMemoSignals(_ signals: MemoSignals, _ body: () async throws -> Void) async throws {
        let barRead: @MainActor @Sendable () -> MechanismPositionStore.CachedBarRead? = {
            signals.looks += 1
            return signals.read
        }
        let probe: @MainActor @Sendable (CGDirectDisplayID) -> NativeOverflowSignals.Memo? = { _ in signals.memo }
        let lastRead: @MainActor @Sendable () -> NativeOverflowSignals.StampedRead? = { signals.lastRead }
        let warm: @MainActor @Sendable (CGDirectDisplayID) async -> Void = { _ in
            signals.warms += 1
            signals.onWarm?(signals)
        }
        try await NativeOverflowSignals.$barRead.withValue(barRead) {
            try await NativeOverflowSignals.$probe.withValue(probe) {
                try await NativeOverflowSignals.$lastStampedRead.withValue(lastRead) {
                    try await NativeOverflowSignals.$warm.withValue(warm) {
                        try await body()
                    }
                }
            }
        }
    }

    private func stamped(_ snapshot: MenuBarSnapshot, endedAt: ContinuousClock.Instant, startedAt: ContinuousClock.Instant? = nil) -> NativeOverflowSignals.StampedRead {
        NativeOverflowSignals.StampedRead(snapshot: snapshot, startedAt: startedAt ?? endedAt - .milliseconds(30), endedAt: endedAt)
    }

    /// A display's bounds that roomyBar's and fullBar's bar is on, and one beside it.
    private var barDisplay: CGRect { CGRect(x: 0, y: 0, width: 1728, height: 1117) }
    private var otherDisplay: CGRect { CGRect(x: 1728, y: 0, width: 1920, height: 1080) }

    @Test("The rule: a memo is no answer only when a newer good read covers the display and disagrees with it", .timeLimit(.minutes(2)))
    func theRule() {
        let present: NativeOverflowReading = .present([chevron])
        let at = ContinuousClock.now
        let memo: NativeOverflowSignals.Memo = (present, at)
        func answer(_ memo: NativeOverflowSignals.Memo?, _ read: NativeOverflowSignals.StampedRead?, on bounds: CGRect? = nil) -> NativeOverflowReading? {
            NativeOverflowSignals.probeAnswer(memo, lastRead: read, on: bounds ?? barDisplay)
        }
        #expect(answer(memo, nil) == present, "no read: the memo")
        #expect(answer(memo, stamped(roomyBar(), endedAt: at - .milliseconds(1))) == present, "an older covering read: the memo")
        #expect(answer(memo, stamped(roomyBar(), endedAt: at)) == nil, "a read that ended as the memo's walk started, disagreeing: none")
        #expect(answer(memo, stamped(roomyBar(), endedAt: at + .milliseconds(50)), on: otherDisplay) == present, "another display's read: the memo")
        let empty = MenuBarSnapshot(agentPID: 1, barFrame: roomyBar().barFrame, items: [])
        #expect(answer(memo, stamped(empty, endedAt: at + .milliseconds(50))) == present, "an empty read: the memo")
        #expect(answer(memo, stamped(roomyBar(), endedAt: at + .milliseconds(50))) == nil, "a newer covering read that disagrees: none")
        #expect(answer(memo, stamped(fullBar(), endedAt: at + .milliseconds(50))) == present, "a newer covering read that agrees: the memo")
        #expect(answer((.absent, at), stamped(roomyBar(), endedAt: at + .milliseconds(50))) == .absent, "agreeing on no »: the memo")
        let straddling = stamped(roomyBar(), endedAt: at + .milliseconds(20), startedAt: at - .milliseconds(20))
        #expect(answer(memo, straddling) == nil, "a read that started before the memo's walk and ended after, disagreeing: none")
        #expect(answer((.unavailable, at), stamped(fullBar(), endedAt: at + .milliseconds(50))) == .unavailable, "an unavailable memo has no activity to disagree with")
        #expect(answer(nil, stamped(roomyBar(), endedAt: at)) == nil, "no memo: none")
    }

    @Test("After a gap, a memo older than a read that disagrees doesn't flip the answer; the look warms and its warm decides", .timeLimit(.minutes(2)))
    func anOlderMemoAfterAGap() async throws {
        let context = Context()
        let controller = try controller(context: context)
        let main = try mainDisplay()
        let signals = MemoSignals()
        signals.read = .read(roomyBar())
        signals.memo = (.absent, .now)
        try await withMemoSignals(signals) {
            #expect(!controller.isNativeOverflowActive(on: main), "roomy")
            try await Task.sleep(for: NativeOverflowFilter.hold + .milliseconds(300))
            // The cached read has expired; the memo saw the » before a read that didn't.
            let memoAt = ContinuousClock.now - .milliseconds(600)
            signals.read = nil
            signals.memo = (.present([chevron]), memoAt)
            signals.lastRead = stamped(roomyBar(), endedAt: memoAt + .milliseconds(100))
            signals.warmsFresh(roomyBar(), memo: .absent)
            let heard = context.overflowChanges
            let looks = signals.looks
            #expect(!controller.isNativeOverflowActive(on: main), "the memo is overridden: what was reported stands")
            let warmLooked = try await eventually { signals.looks >= looks + 2 }
            #expect(warmLooked, "the warm's own look")
            #expect(signals.warms == 1)
            #expect(controller.overflowObservations.filters[main]?.reported == .inactive)
            #expect(context.overflowChanges == heard, "nothing changed, so the context heard nothing")
        }
    }

    @Test("After a gap, a memo newer than the last read is reported at once, as before", .timeLimit(.minutes(2)))
    func aNewerMemoAfterAGap() async throws {
        let context = Context()
        let controller = try controller(context: context)
        let main = try mainDisplay()
        let signals = MemoSignals()
        signals.read = .read(roomyBar())
        signals.memo = (.absent, .now)
        try await withMemoSignals(signals) {
            #expect(!controller.isNativeOverflowActive(on: main), "roomy")
            try await Task.sleep(for: NativeOverflowFilter.hold + .milliseconds(300))
            let readEnded = ContinuousClock.now - .milliseconds(600)
            signals.read = nil
            signals.lastRead = stamped(roomyBar(), endedAt: readEnded)
            signals.memo = (.present([chevron]), readEnded + .milliseconds(100))
            let heard = context.overflowChanges
            #expect(controller.isNativeOverflowActive(on: main), "the memo came after the read: it answers, after the gap at once")
            #expect(context.overflowChanges == heard + 1)
        }
    }

    @Test("A fresh read that answers for the display decides with the memo beside it: no override, and no warm", .timeLimit(.minutes(2)))
    func aFreshReadDecides() async throws {
        let controller = try controller()
        let main = try mainDisplay()
        let signals = MemoSignals()
        let memoAt = ContinuousClock.now - .milliseconds(300)
        signals.read = .read(roomyBar())
        signals.memo = (.present([chevron]), memoAt)
        signals.lastRead = stamped(roomyBar(), endedAt: memoAt + .milliseconds(100))
        try await withMemoSignals(signals) {
            #expect(!controller.isNativeOverflowActive(on: main), "the read decides")
            try await Task.sleep(for: .milliseconds(300))
            #expect(signals.warms == 0, "the read and the memo are both there: nothing to warm")
        }
    }

    @Test("With a failed read cached, a memo older than a good read that disagrees is overridden: the answer is kept, and one warm runs", .timeLimit(.minutes(2)))
    func aFailedReadAndAnOlderMemo() async throws {
        let context = Context()
        let controller = try controller(context: context)
        let main = try mainDisplay()
        let signals = MemoSignals()
        signals.read = .read(roomyBar())
        signals.memo = (.absent, .now)
        try await withMemoSignals(signals) {
            #expect(!controller.isNativeOverflowActive(on: main), "roomy")
            try await Task.sleep(for: NativeOverflowFilter.hold + .milliseconds(300))
            let memoAt = ContinuousClock.now - .milliseconds(600)
            signals.read = .noRead
            signals.memo = (.present([chevron]), memoAt)
            signals.lastRead = stamped(roomyBar(), endedAt: memoAt + .milliseconds(100))
            let heard = context.overflowChanges
            let warms = signals.warms
            #expect(!controller.isNativeOverflowActive(on: main), "the memo is overridden: what was reported stands")
            let warmed = try await eventually { signals.warms == warms + 1 }
            #expect(warmed, "the look warms, for want of a probe answer")
            try await Task.sleep(for: .milliseconds(300))
            #expect(signals.warms == warms + 1, "one warm: its own look warms no more")
            #expect(context.overflowChanges == heard)
        }
    }

    @Test("At the hold's recheck, a memo older than the read that set the pending flip doesn't cancel it: the flip lands then", .timeLimit(.minutes(2)))
    func theRecheckKeepsThePendingFlip() async throws {
        let context = Context()
        let controller = try controller(context: context)
        let main = try mainDisplay()
        let signals = MemoSignals()
        let memoAt = ContinuousClock.now
        signals.read = .read(fullBar())
        signals.memo = (.present([chevron]), memoAt)
        try await withMemoSignals(signals) {
            #expect(controller.isNativeOverflowActive(on: main), "the » is there")
            let heard = context.overflowChanges
            // The » goes: a scan's fresh read says so, after the memo's walk.
            signals.read = .read(roomyBar())
            signals.lastRead = stamped(roomyBar(), endedAt: .now)
            #expect(controller.isNativeOverflowActive(on: main), "held back")
            #expect(controller.overflowObservations.filters[main]?.pending?.state == .inactive)
            // By the recheck the read has expired; the memo, from before it, still says present.
            signals.read = nil
            signals.warmsFresh(roomyBar(), memo: .absent)
            // Two looks so far. The recheck is the third, and it warms; the warm's look, the fourth, lands the flip when
            // the recheck kept it pending. Without the rule the recheck cancels it, and the fourth look only starts another.
            let warmLooked = try await eventually { signals.warms >= 1 && signals.looks >= 4 }
            #expect(warmLooked, "the recheck warmed, and its warm looked")
            #expect(controller.overflowObservations.filters[main]?.reported == .inactive, "landed at the recheck")
            #expect(context.overflowChanges == heard + 1, "told once")
        }
    }

    @Test("The release: a memo and a newer read that both say the » has gone let the flip proceed as before", .timeLimit(.minutes(2)))
    func theReleaseProceeds() async throws {
        for afterAGap in [false, true] {
            let controller = try controller()
            let main = try mainDisplay()
            let signals = MemoSignals()
            signals.read = .read(fullBar())
            signals.memo = (.present([chevron]), .now)
            try await withMemoSignals(signals) {
                #expect(controller.isNativeOverflowActive(on: main), "the » is there")
                if afterAGap { try await Task.sleep(for: NativeOverflowFilter.hold + .milliseconds(300)) }
                // The » has gone. The read that saw it is 1.4 s old, so not cached; the memo is older still.
                let now = ContinuousClock.now
                signals.read = nil
                signals.lastRead = stamped(roomyBar(), endedAt: now - .milliseconds(1400))
                signals.memo = (.absent, now - .milliseconds(1600))
                let state = controller.filteredOverflowState(on: main)
                if afterAGap {
                    #expect(state == .inactive, "after a gap: at once")
                } else {
                    #expect(state.isActive, "held back")
                    #expect(controller.overflowObservations.filters[main]?.pending?.state == .inactive, "a pending flip")
                }
            }
        }
    }

    @Test("A first look whose memo is overridden is unknown, and the context hears it; the warm's look then reports at once", .timeLimit(.minutes(2)))
    func aFirstLookWithAnOverriddenMemo() async throws {
        let context = Context()
        let controller = try controller(context: context)
        let main = try mainDisplay()
        let signals = MemoSignals()
        let memoAt = ContinuousClock.now - .milliseconds(600)
        signals.memo = (.present([chevron]), memoAt)
        signals.lastRead = stamped(roomyBar(), endedAt: memoAt + .milliseconds(100))
        signals.warmsFresh(roomyBar(), memo: .absent)
        try await withMemoSignals(signals) {
            let heard = context.overflowChanges
            #expect(controller.filteredOverflowState(on: main) == .unknown)
            #expect(context.overflowChanges == heard + 1, "nothing to unknown")
            let landed = try await eventually { controller.overflowObservations.filters[main]?.reported == .inactive }
            #expect(landed, "the warm's look")
            #expect(context.overflowChanges == heard + 2, "unknown to inactive, at once")
        }
    }
}
