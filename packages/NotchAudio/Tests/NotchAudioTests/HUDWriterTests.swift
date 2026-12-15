//
//  HUDWriterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
@testable import NotchAudio
import Testing

/// A level control over a value, with a route that can change and writes and reads that can be held
/// or made to fail.
final class FakeControl: HUDLevelControl, @unchecked Sendable {
    let lock = NSLock()
    var level = HUDLevel(value: 0.5)
    /// The output keys apply to now.
    var current: UInt32? = 1
    var writes: [UInt32] = []
    /// Writes from this one on fail (1-based); nil never.
    var failFrom: Int?
    var partial = false
    var readFails = false
    let gate = DispatchSemaphore(value: 0)
    var holdsWrites = false
    var holdsReads = false
    /// Runs inside apply, before the write lands, as a change racing it.
    var duringApply: () -> Void = { /* Nothing. */ }
    var part = HUDPart.volume
    /// The output's data source.
    var source: UInt32? = 1
    /// The levels apply was given, to see which read the step came from.
    var appliedFrom: [HUDLevel] = []
    var reads = 0
    /// Holds this read (1-based) until `gate` is signalled.
    var holdsRead: Int?

    func resolve(on _: CGDirectDisplayID) -> HUDRoute? {
        lock.withLock { current.map { HUDRoute(part: part, id: $0, dataSource: source) } }
    }

    /// Holds this `isCurrent` call (1-based) until `gate` is signalled, after signalling `entered`.
    var holdsIsCurrent: Int?
    var isCurrentCalls = 0
    let entered = DispatchSemaphore(value: 0)

    func isCurrent(_ route: HUDRoute, on _: CGDirectDisplayID) -> Bool {
        let number = lock.withLock { () -> Int in
            isCurrentCalls += 1
            return isCurrentCalls
        }
        if holdsIsCurrent == number {
            entered.signal()
            gate.wait()
        }
        return lock.withLock { current == route.id && source == route.dataSource }
    }

    func sample(_: HUDRoute, for _: HUDKey) -> HUDSample? {
        let (hold, number) = lock.withLock { () -> (Bool, Int) in
            reads += 1
            return (holdsReads, reads)
        }
        if hold || holdsRead == number { gate.wait() }
        return lock.withLock { readFails ? nil : HUDSample(level: level, canApply: true) }
    }

    /// Sets refused by the claim.
    var refusedClaims = 0

    func apply(_ key: HUDKey, step: HUDStep, from current: HUDLevel, to route: HUDRoute, claim: () -> Bool) -> HUDWriteResult {
        if lock.withLock({ holdsWrites }) { gate.wait() }
        duringApply()
        guard claim() else {
            lock.withLock { refusedClaims += 1 }
            return .cancelled(nil)
        }
        return lock.withLock {
            appliedFrom.append(current)
            writes.append(route.id)
            if let failFrom, writes.count >= failFrom {
                return partial ? .partial(HUDLevel(value: current.value, isMuted: false)) : .failed
            }
            level = HUDWriter.expected(after: key, step: step, from: current)
            return .applied(level)
        }
    }
}

/// What the writer told the rest of the module.
final class HostLog: @unchecked Sendable {
    let lock = NSLock()
    var shown: [HUDPresentation] = []
    var presented: [HUDPresentation] = []
    var passed: [HUDPressID] = []
    var failedParts: [HUDPart] = []
    var suspendedParts: [HUDPart] = []
    var failures: [HUDPresentation] = []
    var levels: [HUDPart: HUDLevel] = [:]
    var retargets: [HUDPressID: HUDTarget] = [:]
    var stale = 0
    var unanswered: [ContinuousClock.Instant?] = []
    /// How the presenter answers.
    var answer: @Sendable (HUDPresentation) -> HUDPresentOutcome = { .placed(request: $0.request, surface: $0.surface, generation: $0.generation) }
    var active: CGDirectDisplayID? = 1
    var retarget: HUDTarget?
    var commits = true
    var clock = ContinuousClock.now
    /// While set, the retarget question waits on it, after signalling `retargetEntered`.
    var retargetGate: DispatchSemaphore?
    let retargetEntered = DispatchSemaphore(value: 0)
    /// Runs as the presenter is asked, before it answers.
    var duringPresent: @Sendable () -> Void = { /* Nothing. */ }

    var lastShown: HUDPresentation? {
        lock.withLock { shown.last }
    }

    func set(_ change: (HostLog) -> Void) {
        lock.withLock { change(self) }
    }
}

func makeWriter(
    _ controls: [HUDPart: any HUDLevelControl],
    _ log: HostLog,
    passRest: @escaping @Sendable (HUDPressID) -> Void = { _ in /* Recorded below. */ },
    partStopped: @escaping @Sendable (HUDPart, HUDPartEffect) -> Void = { _, _ in /* Recorded below. */ },
    retargeted: @escaping @Sendable (HUDPressID, HUDTarget) -> Void = { _, _ in /* Recorded below. */ }
) -> HUDWriter {
    let host = HUDWriterHost(
        now: { log.lock.withLock { log.clock } },
        activeDisplay: { log.lock.withLock { log.active } },
        retarget: { _, _ in
            if let gate = log.lock.withLock({ log.retargetGate }) {
                log.retargetEntered.signal()
                gate.wait()
            }
            return log.lock.withLock { log.retarget }
        },
        retargeted: { press, target in
            retargeted(press, target)
            log.lock.withLock { log.retargets[press] = target }
        },
        present: { presentation, _ in
            log.lock.withLock { log.duringPresent }()
            let answer = log.lock.withLock {
                log.presented.append(presentation)
                return log.answer
            }
            return answer(presentation)
        },
        show: { presentation in log.lock.withLock { log.shown.append(presentation) } },
        showFailure: { presentation in
            log.lock.withLock {
                log.failures.append(presentation)
                log.shown.append(presentation)
            }
        },
        passRest: { press in
            passRest(press)
            log.lock.withLock { log.passed.append(press) }
        },
        partStopped: { part, effect in
            partStopped(part, effect)
            log.lock.withLock {
                switch effect {
                case .fail: log.failedParts.append(part)
                case .suspend: log.suspendedParts.append(part)
                case .none: break
                }
            }
        },
        noteLevel: { part, level in log.lock.withLock { log.levels[part] = level } },
        admissionStale: { log.lock.withLock { log.stale += 1 } },
        mayCommit: { _, _ in log.lock.withLock { log.commits } },
        oldestUnanswered: { oldest in log.lock.withLock { log.unanswered.append(oldest) } }
    )
    return HUDWriter(queue: DispatchQueue(label: "test.hud-writer"), host: host, controls: controls)
}

@Suite("HUD writer", .serialized)
struct HUDWriterTests {
    private func writer(_ control: FakeControl, _ log: HostLog) -> HUDWriter {
        makeWriter([.volume: control], log)
    }

    nonisolated(unsafe) private static var serial = 0

    private func request(_ press: HUDPressID, first: Bool, at time: ContinuousClock.Instant, last: HUDLevel? = HUDLevel(value: 0.5)) -> HUDWriteRequest {
        Self.serial += 1
        return HUDWriteRequest(id: Self.serial, press: press, step: .plain, eventTime: time, display: 1, surface: "notch-1", generation: 1, isFirst: first, lastKnown: last)
    }

    private let up = HUDPressID(serial: 1, key: .soundUp)

    @Test("A down shows the HUD for its own request before the level changes, then applies one step")
    func oneStep() {
        let control = FakeControl(), log = HostLog()
        let writer = writer(control, log)
        let first = request(up, first: true, at: log.clock)
        writer.enqueue(first)
        writer.waitUntilIdle()
        #expect(control.level.value == 0.5625)
        #expect(log.presented.map(\.request) == [first.id])
        #expect(log.presented.map(\.level?.value) == [0.5625])
        #expect(log.passed.isEmpty && log.failedParts.isEmpty)
    }

    @Test("Repeats queued behind a slow step fold into one step while they're still inside the window")
    func foldsInsideTheWindow() {
        let control = FakeControl(), log = HostLog()
        let presenting = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        log.answer = { presentation in
            if presentation.level?.value == 0.5625 {
                presenting.signal()
                release.wait()
            }
            return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
        }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        presenting.wait()
        for _ in 1 ... 6 {
            writer.enqueue(request(up, first: false, at: log.clock))
        }
        release.signal()
        writer.waitUntilIdle()
        #expect(control.writes.count == 2, "The down, then one step for six repeats")
        #expect(control.level.value == 0.625)
    }

    @Test("A blocked writer with 24 queued repeats, then release: the level rises by at most one step")
    func backlogRisesAtMostOneStep() {
        let control = FakeControl(), log = HostLog()
        let taken = log.clock
        let release = DispatchSemaphore(value: 0)
        log.answer = { presentation in
            release.wait()
            return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
        }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: taken))
        for index in 1 ... 24 {
            writer.enqueue(request(up, first: false, at: taken + .milliseconds(30 * index)))
        }
        log.set { $0.clock = taken + .seconds(2) }
        release.signal()
        writer.waitUntilIdle()
        #expect(control.level.value <= 0.5625)
    }

    @Test("While a request is in flight it counts for liveness, even with nothing queued behind it")
    func inFlightCountsForLiveness() {
        let control = FakeControl(), log = HostLog()
        control.holdsReads = true
        let writer = writer(control, log)
        let taken = log.clock
        writer.enqueue(request(up, first: true, at: taken))
        // The system read is blocked: the queue is empty, but the request is still unanswered.
        Thread.sleep(forTimeInterval: 0.05)
        let oldest = log.lock.withLock { log.unanswered.last ?? nil }
        #expect(oldest == taken)
        var liveness = HUDLiveness()
        liveness.writerOldestPending = oldest
        #expect(!liveness.isLive(at: taken + .milliseconds(300)), "A down 300 ms later passes")
        control.lock.withLock { control.holdsReads = false }
        control.gate.signal()
        writer.waitUntilIdle()
        #expect(log.lock.withLock { log.unanswered.last ?? nil } == nil, "Cleared once process() returned")
    }

    @Test("A down and two repeats apply, then the third write fails: nothing more applies, the HUD says so, the part goes at once")
    func failureStopsThePress() {
        let control = FakeControl(), log = HostLog()
        control.failFrom = 3
        let writer = writer(control, log)
        for first in [true, false, false, false] {
            writer.enqueue(request(up, first: first, at: log.clock))
            writer.waitUntilIdle()
        }
        #expect(control.level.value == 0.625, "Two steps, then nothing")
        #expect(control.writes.count == 3, "The fourth event was never written")
        #expect(log.passed.first == up, "The press passes from the failure")
        #expect(log.failedParts == [.volume])
        #expect(log.lastShown?.failed == true)
        #expect(log.lastShown?.level?.value == 0.625, "Couldn't change: the level shown is unchanged")
    }

    @Test("A failed fresh read says \"couldn't change\" with the last known level, and the part goes")
    func failedRead() {
        let control = FakeControl(), log = HostLog()
        control.readFails = true
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock, last: HUDLevel(value: 0.3)))
        writer.waitUntilIdle()
        #expect(log.lastShown == HUDPresentation(request: log.lastShown?.request ?? 0, part: .volume, level: HUDLevel(value: 0.3), failed: true, surface: "notch-1", generation: 1))
        #expect(log.failedParts == [.volume])
    }

    @Test("A blocked writer with 24 queued repeats, then the first write fails: nothing applies")
    func failureUnderBacklog() {
        let control = FakeControl(), log = HostLog()
        control.failFrom = 1
        control.holdsWrites = true
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        for _ in 1 ... 24 {
            writer.enqueue(request(up, first: false, at: log.clock))
        }
        control.lock.withLock { control.holdsWrites = false }
        control.gate.signal()
        writer.waitUntilIdle()
        #expect(control.level.value == 0.5)
        #expect(control.writes.count == 1)
        #expect(log.passed == [up])
    }

    @Test("A partial write isn't undone: the HUD shows what was applied, and the part goes unavailable")
    func partialWrite() {
        let control = FakeControl(), log = HostLog()
        control.level = HUDLevel(value: 0.5, isMuted: true)
        control.failFrom = 1
        control.partial = true
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(log.lastShown?.level == HUDLevel(value: 0.5, isMuted: false))
        #expect(log.failedParts == [.volume])
    }

    @Test("The output changing mid-hold stops the press with \"couldn't change\": the new output doesn't move")
    func routeChangeMidHold() {
        let control = FakeControl(), log = HostLog()
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        control.lock.withLock { control.current = 2 }
        writer.enqueue(request(up, first: false, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes == [1], "Nothing written to output 2")
        #expect(log.passed == [up])
        #expect(log.lastShown?.failed == true)
    }

    @Test("The default output changes while the writer waits for placement: the write doesn't land on the new one")
    func routeChangeDuringPlacement() {
        let control = FakeControl(), log = HostLog()
        log.answer = { presentation in
            control.lock.withLock { control.current = 2 }
            return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
        }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        #expect(log.lastShown?.failed == true)
    }

    @Test("Quick Search opening or the screen locking after the acknowledgement cancels the write, and says so")
    func admissionLostAfterAcknowledgement() {
        let control = FakeControl(), log = HostLog()
        log.answer = { presentation in
            log.lock.withLock { log.commits = false }
            return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
        }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        #expect(log.lastShown?.failed == true)
        #expect(log.failedParts.isEmpty, "Not the part's fault")
    }

    @Test("No answer from the presenter before the deadline: nothing changes and nothing shows")
    func presenterNeverAnswers() {
        let control = FakeControl(), log = HostLog()
        log.answer = { _ in .noAnswer }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        #expect(log.shown.isEmpty)
    }

    @Test("A presentation that showed too late says \"couldn't change\"")
    func lateAnswer() {
        let control = FakeControl(), log = HostLog()
        log.answer = { _ in .late }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        #expect(log.lastShown?.failed == true)
    }

    @Test("An unplaced HUD passes the press; a request past its deadline is ignored")
    func unplacedAndLate() {
        let control = FakeControl(), log = HostLog()
        log.answer = { _ in .unplaced }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        #expect(log.passed == [up])
        let later = HUDPressID(serial: 2, key: .soundUp)
        log.answer = { .placed(request: $0.request, surface: $0.surface, generation: $0.generation) }
        writer.enqueue(request(later, first: true, at: log.clock - .milliseconds(300)))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty, "Older than the deadline when the writer reached it")
    }

    @Test("An acknowledgement for another request, Surface or generation isn't this request's")
    func mismatchedAcknowledgement() {
        let control = FakeControl(), log = HostLog()
        log.answer = { .placed(request: $0.request + 1, surface: $0.surface, generation: $0.generation) }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        log.answer = { .placed(request: $0.request, surface: "notch-2", generation: $0.generation) }
        writer.enqueue(request(HUDPressID(serial: 2, key: .soundUp), first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
    }

    @Test("The active bar moved with no signal before the press's first step: nothing applies unless the new display admits it")
    func activeDisplayMoved() {
        let control = FakeControl(), log = HostLog()
        log.active = 2
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        #expect(log.stale == 1)
        #expect(log.passed == [up])
        let next = HUDPressID(serial: 2, key: .soundUp)
        log.retarget = HUDTarget(display: 2, surface: "notch-2", generation: 5)
        writer.enqueue(request(next, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.count == 1)
        #expect(log.presented.last?.surface == "notch-2", "The HUD goes where the bar is now")
        #expect(log.presented.last?.generation == 5)
    }

    @Test("Dropping everything, on a route change or at stop, says \"couldn't change\" for the press in flight too")
    func dropAll() {
        let control = FakeControl(), log = HostLog()
        let presenting = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        log.answer = { presentation in
            presenting.signal()
            release.wait()
            return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
        }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock, last: HUDLevel(value: 0.4)))
        // The lone down is being presented when the drop comes.
        presenting.wait()
        writer.dropAll()
        release.signal()
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty, "Dropped while it was being presented: nothing applies")
        #expect(log.passed.contains(up))
        #expect(log.suspendedParts == [.volume], "Out of the snapshot for now: a drop isn't a failure")
        #expect(log.failedParts.isEmpty)
        #expect(log.shown.contains { $0.failed && $0.level?.value == 0.4 })
    }

    @Test("A drop at quit can be silent")
    func silentDrop() {
        let control = FakeControl(), log = HostLog()
        control.holdsWrites = true
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.enqueue(request(up, first: false, at: log.clock))
        writer.dropAll(silently: true)
        control.lock.withLock { control.holdsWrites = false }
        control.gate.signal()
        writer.waitUntilIdle()
        let anyFailed = log.lock.withLock { log.shown.contains { $0.failed } }
        #expect(!anyFailed, "Nothing shows at quit")
        #expect(control.writes.count <= 1, "Only the write already committing")
    }

    // MARK: Round 3

    @Test("The last check comes immediately before the Set: a final read held while admission goes, or the clock runs out, sets nothing")
    func finalCheckBeforeTheSet() {
        let control = FakeControl(), log = HostLog()
        control.holdsRead = 2
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        Thread.sleep(forTimeInterval: 0.05)
        log.set { $0.commits = false }
        control.gate.signal()
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty, "Admission went while the final read was held")
        let later = HUDPressID(serial: 2, key: .soundUp)
        control.lock.withLock {
            control.reads = 0
            control.holdsRead = 2
        }
        log.set { $0.commits = true }
        let taken = log.clock
        writer.enqueue(request(later, first: true, at: taken))
        Thread.sleep(forTimeInterval: 0.05)
        log.set { $0.clock = taken + .seconds(1) }
        control.gate.signal()
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty, "The clock ran past the deadline during the final read")
    }

    @Test("A mute while placement is pending: the step comes from the fresh read, with its mute")
    func stepFromTheFreshRead() {
        let control = FakeControl(), log = HostLog()
        log.answer = { presentation in
            control.lock.withLock { control.level = HUDLevel(value: 0.5, isMuted: true) }
            return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
        }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.appliedFrom == [HUDLevel(value: 0.5, isMuted: true)])
    }

    @Test("Another data source on the same device and capability is another route: no Set on it")
    func dataSourceIsPartOfTheRoute() {
        let control = FakeControl(), log = HostLog()
        log.answer = { presentation in
            control.lock.withLock { control.source = 2 }
            return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
        }
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
    }

    @Test("A first step that expires abandons the press without switching its part off; a later step with no route does the same")
    func expiredFirstStep() {
        let control = FakeControl(), log = HostLog()
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock - .milliseconds(300)))
        writer.waitUntilIdle()
        #expect(log.passed == [up])
        #expect(log.failedParts.isEmpty && log.suspendedParts.isEmpty)
        let orphan = HUDPressID(serial: 9, key: .soundUp)
        writer.enqueue(request(orphan, first: false, at: log.clock))
        writer.waitUntilIdle()
        #expect(log.passed.last == orphan, "No stored route: abandoned")
        #expect(log.failedParts.isEmpty && log.suspendedParts.isEmpty)
        #expect(control.writes.isEmpty)
    }

    @Test("A drop of volume on an audio device change leaves a pending brightness press alone")
    func deviceChangeDropsOnlyVolume() {
        let volume = FakeControl(), brightness = FakeControl(), log = HostLog()
        brightness.part = .brightness
        volume.holdsWrites = true
        let writer = makeWriter([.volume: volume, .brightness: brightness], log)
        writer.enqueue(request(up, first: true, at: log.clock))
        let bright = HUDPressID(serial: 5, key: .brightnessUp)
        writer.enqueue(request(bright, first: true, at: log.clock))
        writer.dropAll(.volume)
        volume.lock.withLock { volume.holdsWrites = false }
        volume.gate.signal()
        writer.waitUntilIdle()
        #expect(brightness.writes.count == 1, "Brightness wrote")
        #expect(log.suspendedParts == [.volume])
        #expect(!log.passed.contains(bright))
    }

    @Test("A failure from idle presents its own \"couldn't change\", with an indeterminate bar when no level is known")
    func failureFromIdle() {
        let control = FakeControl(), log = HostLog()
        control.readFails = true
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock, last: nil))
        writer.waitUntilIdle()
        #expect(log.failures.count == 1)
        #expect(log.failures.first?.level == nil, "Indeterminate")
        #expect(log.failures.first?.surface == "notch-1", "On the press's own admitted Surface")
    }

    @Test("Levels read and written are kept, for a later \"couldn't change\"")
    func levelsAreNoted() {
        let control = FakeControl(), log = HostLog()
        let writer = writer(control, log)
        writer.enqueue(request(up, first: true, at: log.clock))
        writer.waitUntilIdle()
        #expect(log.levels[.volume] == HUDLevel(value: 0.5625))
    }

    @Test("A released press with no queued work leaves nothing behind, however many presses there were")
    func routesAreBounded() {
        let control = FakeControl(), log = HostLog()
        let writer = writer(control, log)
        for serial in 1 ... 200 {
            let press = HUDPressID(serial: serial, key: .soundUp)
            writer.enqueue(request(press, first: true, at: log.clock))
            writer.waitUntilIdle()
            if serial % 3 == 0 {
                writer.abandon(press)
            } else {
                writer.release(press)
            }
        }
        // Expired presses, abandoned without an up.
        for serial in 201 ... 220 {
            writer.enqueue(request(HUDPressID(serial: serial, key: .soundUp), first: true, at: log.clock - .seconds(1)))
        }
        writer.waitUntilIdle()
        #expect(writer.trackedPresses == 0)
    }
}
