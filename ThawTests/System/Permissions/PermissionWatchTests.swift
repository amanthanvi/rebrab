//
//  PermissionWatchTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCore
import Testing
@testable import Thaw

/// The permission watch (ONB-016): transitions only, never a startup value; Screen Recording taken back only on a
/// confirmed revocation or a refused capture; never a request. Fake reads, a private gate and private centers: no test
/// hears the app's own notifications, and only liveSteadyRead reads TCC, by preflight.
@MainActor
@Suite("Permission watch", .serialized, .scratchDefaults)
struct PermissionWatchTests {
    // MARK: T1: transitions

    @Test("Accessibility lost and back reaches every owner once each; steady reads and subscribing send nothing")
    func transitions() async throws {
        let rig = Rig(trusted: true, screenRecording: true)
        let first = Collector(rig.watch.transitions())
        let second = Collector(rig.watch.transitions())
        for _ in 0 ..< 3 {
            rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        }
        rig.reads.trusted = false
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        #expect(!rig.permissions.accessibility.hasPermission)
        #expect(rig.watch.lostWhileRunning == [.accessibility])
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        rig.reads.trusted = true
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        let expected = [Transition(grant: .accessibility, granted: false), Transition(grant: .accessibility, granted: true)]
        try await first.wait(for: 2)
        try await second.wait(for: 2)
        try await Task.sleep(for: .milliseconds(50))
        #expect(first.values == expected)
        #expect(second.values == expected)
        #expect(rig.sleeps.trustChanges == 2, "each transition counts, lost and regained")
        #expect(rig.watch.lostWhileRunning.isEmpty)
        rig.asks.expectNone()
    }

    @Test("The tick reads Accessibility; a paused gate stops it; resuming reads both, Screen Recording though ungranted")
    func gate() async throws {
        let rig = Rig(trusted: true, screenRecording: false)
        let gate = IdleGate(center: NotificationCenter())
        rig.watch.start(rig.triggers(gate: gate))
        try await until { rig.reads.accessibilityReads >= 2 }
        #expect(rig.reads.preflightReads == 0, "the tick doesn't read an ungranted Screen Recording")
        gate.note(.displaysSlept)
        let paused = rig.reads.accessibilityReads
        try await Task.sleep(for: .milliseconds(250))
        #expect(rig.reads.accessibilityReads <= paused + 1, "at most a tick already queued")
        gate.note(.displaysWoke)
        try await until { rig.reads.preflightReads == 1 }
        rig.asks.expectNone()
    }

    @Test("The app's word that Accessibility is gone, macOS's list changing and an activation each read")
    func triggers() async throws {
        let rig = Rig(trusted: true, screenRecording: false)
        let triggers = rig.triggers(gate: IdleGate(center: NotificationCenter()), interval: 3600)
        rig.watch.start(triggers)
        rig.reads.trusted = false
        triggers.app.post(name: AccessibilityTrustSignal.lost, object: nil)
        try await until { !rig.permissions.accessibility.hasPermission }
        rig.reads.trusted = true
        triggers.system.post(name: AccessibilityTrustSignal.systemListChanged, object: nil)
        try await until { rig.permissions.accessibility.hasPermission }
        triggers.app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await until { rig.reads.preflightReads == 1 }
        rig.asks.expectNone()
    }

    // MARK: T1-SR: Screen Recording

    @Test("A grant the probe set while the preflight reads false is never taken back, and nothing is deleted")
    func steadyFalseKeepsTheGrant() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [false])
        let collector = Collector(rig.watch.transitions())
        let validity = rig.watchImageValidity()
        for _ in 0 ..< 4 {
            rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "test")
        }
        await rig.watch.confirmationFinished()
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.permissions.screenRecording.hasPermission)
        #expect(collector.values.isEmpty)
        #expect(rig.capture.adopted.isEmpty && rig.capture.retired == 0)
        #expect(validity.removals == 0)
        validity.end()
    }

    @Test("A preflight that read true and reads false once is a blip; twice, a second apart, a revocation")
    func revocationNeedsTwoReads() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, false, true, false, false])
        let collector = Collector(rig.watch.transitions())
        let validity = rig.watchImageValidity()
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        await rig.watch.confirmationFinished()
        #expect(rig.permissions.screenRecording.hasPermission, "the second read said true")
        #expect(rig.sleeps.values == [PermissionWatch.confirmDelay])
        #expect(rig.capture.retired == 0)

        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        await rig.watch.confirmationFinished()
        #expect(!rig.permissions.screenRecording.hasPermission)
        #expect(rig.capture.adopted == [false])
        #expect(rig.capture.retired == 1, "every capture stream retired at once")
        #expect(rig.watch.lostWhileRunning == [.screenRecording])
        try await collector.wait(for: 1)
        #expect(collector.values == [Transition(grant: .screenRecording, granted: false)])
        try await until { validity.removals == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(validity.removals == 1)
        validity.end()
        rig.asks.expectNone()
    }

    @Test("Back while running: adopted, owners told, and left pending a relaunch; the tick never read it meanwhile")
    func regain() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, false, false])
        let collector = Collector(rig.watch.transitions())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        await rig.watch.confirmationFinished()
        let reads = rig.reads.preflightReads
        rig.reads.preflight = [true]
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        #expect(rig.reads.preflightReads == reads, "ungranted: the tick doesn't read it")
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "activation")
        #expect(rig.permissions.screenRecording.hasPermission)
        #expect(rig.capture.adopted == [false, true])
        #expect(rig.watch.screenRecordingPendingRelaunch)
        #expect(rig.watch.lostWhileRunning.isEmpty)
        try await collector.wait(for: 2)
        #expect(collector.values.map(\.granted) == [false, true])
        rig.asks.expectNone()
    }

    @Test("A capture the person refused takes the grant back at once; with no grant it does nothing")
    func refusedCapture() async throws {
        let rig = Rig(trusted: true, screenRecording: true)
        rig.watch.captureDeclined()
        #expect(!rig.permissions.screenRecording.hasPermission)
        #expect(rig.capture.adopted == [false] && rig.capture.retired == 1)
        rig.watch.captureDeclined()
        #expect(rig.capture.retired == 1)
        rig.asks.expectNone()
    }

    // MARK: A steady grant, read off the main thread

    @Test("The live read of a steady grant needs no main thread: it answers while the main thread waits")
    func liveSteadyRead() throws {
        let read = try #require(PermissionWatch.Read.live.steadyPreflight)
        let answered = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await read()
            answered.signal()
        }
        #expect(answered.wait(timeout: .now() + 5) == .success)
    }

    @Test("Only the first look at a grant reads on the main thread; steady ones don't, and true changes nothing")
    func steadyGrant() async throws {
        let rig = Rig(trusted: true, screenRecording: true, slow: SlowPreflight())
        let collector = Collector(rig.watch.transitions())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        #expect(rig.reads.preflightReads == 1 && rig.slow.started == 0)
        for look in 1 ... 3 {
            rig.watch.readNow(screenRecordingWhileUngranted: look == 2, cause: "tick")
            try await rig.answer(true)
            #expect(rig.slow.started == look)
        }
        #expect(rig.reads.preflightReads == 1)
        #expect(rig.slow.onMainThread == 0)
        #expect(rig.permissions.screenRecording.hasPermission)
        #expect(collector.values.isEmpty && rig.capture.adopted.isEmpty && rig.sleeps.values.isEmpty)
        rig.asks.expectNone()
    }

    @Test("Looks asked for during a slow read never start a second: they share one afterwards")
    func oneAtATime() async throws {
        let rig = Rig(trusted: true, screenRecording: true, slow: SlowPreflight())
        for _ in 0 ..< 20 {
            rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        }
        try await rig.answer(true)
        #expect(rig.watch.steadyRead != nil, "the looks asked for meanwhile get theirs")
        try await rig.answer(true)
        #expect(rig.watch.steadyRead == nil)
        #expect(rig.slow.started == 2 && rig.reads.preflightReads == 1)
    }

    @Test("A false answer decides nothing: the main actor reads again, and only its own false begins a confirmation")
    func falseAnswerReadsAgain() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, true, false, false], slow: SlowPreflight())
        let collector = Collector(rig.watch.transitions())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        try await rig.answer(false)
        #expect(rig.reads.preflightReads == 2)
        #expect(rig.sleeps.values.isEmpty, "read again, it was true")

        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        try await rig.answer(false)
        await rig.watch.confirmationFinished()
        #expect(rig.reads.preflightReads == 4, "this one and the confirming one, a second later")
        #expect(rig.sleeps.values == [PermissionWatch.confirmDelay])
        #expect(rig.capture.adopted == [false] && rig.capture.retired == 1)
        try await collector.wait(for: 1)
        #expect(collector.values == [Transition(grant: .screenRecording, granted: false)])
    }

    @Test("Turned on after a look that said no, then adopted by the app's own refresh: told, and a relaunch offered")
    func regainBeforeTheAppsOwnRefresh() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, false, true], slow: SlowPreflight())
        let collector = Collector(rig.watch.transitions())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.captureDeclined()
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "activation")
        #expect(!rig.permissions.screenRecording.hasPermission)
        // The app becomes active: the watch hears it first, then Screen Recording's own refresh adopts what it reads.
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "activation")
        rig.permissions.screenRecording.adopt(true)
        #expect(rig.watch.lostWhileRunning.isEmpty && rig.watch.screenRecordingPendingRelaunch)
        #expect(rig.capture.adopted == [false, true])
        try await collector.wait(for: 2)
        #expect(collector.values.map(\.granted) == [false, true])
        #expect(rig.slow.started == 0, "with no grant, every read is the main actor's own")
    }

    @Test("A capture refused after a regain stands: no read that began before the grant is left to bring it back")
    func refusalAfterARegain() async throws {
        let rig = Rig(trusted: true, screenRecording: false, preflight: [true], slow: SlowPreflight())
        let collector = Collector(rig.watch.transitions())
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "activation")
        rig.permissions.screenRecording.adopt(true)
        rig.watch.captureDeclined()
        try await collector.wait(for: 2)
        try await Task.sleep(for: .milliseconds(50))
        #expect(collector.values.map(\.granted) == [true, false])
        #expect(!rig.permissions.screenRecording.hasPermission)
        #expect(rig.slow.started == 0)
    }

    @Test("A capture refused during a read stands, whatever the read says: no regain, no confirmation", arguments: [true, false])
    func refusedDuringARead(answer: Bool) async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true], slow: SlowPreflight())
        let collector = Collector(rig.watch.transitions())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "activation")
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "resume")
        rig.watch.captureDeclined()
        try await rig.answer(answer)
        #expect(!rig.permissions.screenRecording.hasPermission)
        #expect(rig.watch.steadyRead == nil && rig.sleeps.values.isEmpty)
        #expect(rig.reads.preflightReads == 1 && rig.slow.started == 1)
        #expect(rig.capture.adopted == [false] && rig.capture.retired == 1)
        try await collector.wait(for: 1)
        #expect(collector.values.map(\.granted) == [false])
    }

    @Test("Lost and granted again elsewhere during a read: the late answer is dropped, and the look that replaces it judges by now", arguments: [true, false])
    func changedDuringARead(answer: Bool) async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, false], slow: SlowPreflight())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.captureDeclined()
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "activation")
        // As ScreenCaptureKit's probe does, while the preflight lags it.
        rig.permissions.screenRecording.adopt(true)
        try await rig.answer(answer)
        #expect(rig.reads.preflightReads == 3, "looked again")
        #expect(rig.permissions.screenRecording.hasPermission, "a preflight that lags the grant never takes it back")
        #expect(rig.sleeps.values.isEmpty)
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        #expect(rig.reads.preflightReads == 4 && rig.slow.started == 1, "not steady, so read on the main actor")
    }

    @Test("A false answer dropped because the grant went still counts as read: a grant the preflight then lags behind is kept")
    func droppedFalseAnswerCounts() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, false], slow: SlowPreflight())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.captureDeclined()
        try await rig.answer(false)
        rig.permissions.screenRecording.adopt(true)
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        #expect(rig.reads.preflightReads == 2 && rig.slow.started == 1, "not steady, so read on the main actor")
        #expect(rig.sleeps.values.isEmpty, "false before and false now begins no confirmation")
        #expect(rig.permissions.screenRecording.hasPermission)
    }

    @Test("Unless something read true after it began: then a later revocation is still seen")
    func droppedFalseAnswerIsOlder() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, true, false], slow: SlowPreflight())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig.watch.captureDeclined()
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "activation")
        #expect(rig.permissions.screenRecording.hasPermission, "back")
        rig.watch.captureDeclined()
        try await rig.answer(false)
        rig.permissions.screenRecording.adopt(true)
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        try await rig.answer(false)
        await rig.watch.confirmationFinished()
        #expect(rig.sleeps.values == [PermissionWatch.confirmDelay])
        #expect(!rig.permissions.screenRecording.hasPermission)
    }

    @Test("A slow read doesn't keep a watch that is gone")
    func watchGone() async throws {
        let slow = SlowPreflight()
        var rig: Rig? = Rig(trusted: true, screenRecording: true, slow: slow)
        weak let watch = rig?.watch
        rig?.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        rig?.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        try await until { slow.waiting == 1 }
        rig = nil
        #expect(watch == nil)
        slow.answer(false)
    }

    // MARK: Fakes

    typealias Transition = PermissionWatch.Transition
}

/// Waits, a few seconds at most, for a condition the main actor's tasks make true.
@MainActor
private func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    for _ in 0 ..< 300 where !condition() {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition(), sourceLocation: sourceLocation)
}

@MainActor
private final class Reads {
    var trusted: Bool
    /// The preflight's answers in turn; the last one repeats.
    var preflight: [Bool]
    private(set) var accessibilityReads = 0
    private(set) var preflightReads = 0

    init(trusted: Bool, preflight: [Bool]) {
        self.trusted = trusted
        self.preflight = preflight
    }

    func accessibility() -> Bool {
        accessibilityReads += 1
        return trusted
    }

    func nextPreflight() -> Bool {
        preflightReads += 1
        return preflight.count > 1 ? preflight.removeFirst() : preflight[0]
    }
}

/// A steady grant's read that answers only when it's told to, as a slow one does.
@MainActor
private final class SlowPreflight {
    private(set) var started = 0
    private(set) var onMainThread = 0
    private var continuations: [CheckedContinuation<Bool, Never>] = []

    var waiting: Int { continuations.count }

    /// onMain: the thread the watch called its read on.
    func read(onMain: Bool) async -> Bool {
        started += 1
        onMainThread += onMain ? 1 : 0
        return await withCheckedContinuation { continuations.append($0) }
    }

    func answer(_ granted: Bool) {
        guard !continuations.isEmpty else {
            Issue.record("no read is waiting for an answer")
            return
        }
        continuations.removeFirst().resume(returning: granted)
    }
}

/// Every way a permission can ask: none may be used.
@MainActor
private final class Asks {
    var requests = 0
    var asyncChecks = 0
    var opens = 0

    func stub(granted: Bool) -> PermissionStub {
        PermissionStub(
            check: { granted },
            request: { [self] _ in requests += 1 },
            asyncCheck: { [self] in
                asyncChecks += 1
                return granted
            },
            openURL: { [self] _ in opens += 1 }
        )
    }

    func expectNone(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(requests == 0 && asyncChecks == 0 && opens == 0, sourceLocation: sourceLocation)
    }
}

@MainActor
private final class CaptureLog {
    var adopted: [Bool] = []
    var seenTrue = 0
    var retired = 0
}

@MainActor
private final class Removals {
    var removals = 0
    var task: Task<Void, Never> = Task {}
    var suite = ""

    func end() {
        task.cancel()
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

@MainActor
private final class SleepLog {
    var values: [Duration] = []
    /// AccessibilityTrustGeneration bumps, counted instead.
    var trustChanges = 0
}

@MainActor
private final class Collector {
    private(set) var values: [PermissionWatch.Transition] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<PermissionWatch.Transition>) {
        task = Task { [weak self] in
            for await value in stream {
                self?.values.append(value)
            }
        }
    }

    isolated deinit {
        task?.cancel()
    }

    func wait(for count: Int) async throws {
        try await until { values.count >= count }
    }
}

@MainActor
private final class Rig {
    let reads: Reads
    let asks: Asks
    let capture: CaptureLog
    let sleeps: SleepLog
    let permissions: AppPermissions
    let watch: PermissionWatch
    let slow: SlowPreflight

    /// Without a slow read, every read is the main actor's own.
    init(trusted: Bool, screenRecording: Bool, preflight: [Bool]? = nil, slow: SlowPreflight? = nil) {
        let reads = Reads(trusted: trusted, preflight: preflight ?? [screenRecording])
        let asks = Asks(), capture = CaptureLog(), sleeps = SleepLog()
        self.reads = reads
        self.asks = asks
        self.capture = capture
        self.sleeps = sleeps
        self.slow = slow ?? SlowPreflight()
        permissions = AppPermissions(
            accessibility: AccessibilityPermission(stub: asks.stub(granted: trusted)),
            screenRecording: ScreenRecordingPermission(stub: asks.stub(granted: screenRecording)),
            fullDiskAccess: FullDiskAccessPermission(stub: asks.stub(granted: true)),
            controlCenterAppList: ControlCenterAppListPermission(stub: asks.stub(granted: true))
        )
        permissions.stopAllChecks()
        var read = PermissionWatch.Read(accessibility: reads.accessibility, screenRecordingPreflight: reads.nextPreflight)
        if let slow { read.steadyPreflight = { await slow.read(onMain: pthread_main_np() != 0) } }
        watch = PermissionWatch(
            permissions: permissions,
            read: read,
            capture: .init(
                adoptCache: { capture.adopted.append($0) },
                notePreflightSeenTrue: { capture.seenTrue += 1 },
                retireAll: { capture.retired += 1 }
            ),
            sleep: { sleeps.values.append($0) },
            trustChanged: { sleeps.trustChanges += 1 }
        )
    }

    /// Answers the read under way and waits for the watch to have heard it.
    func answer(_ granted: Bool) async throws {
        try await until { slow.waiting == 1 }
        let ended = watch.steadyRead
        slow.answer(granted)
        try await until { watch.steadyRead != ended }
    }

    func triggers(gate: IdleGate, interval: TimeInterval = 0.05) -> PermissionWatch.Triggers {
        PermissionWatch.Triggers(gate: gate, interval: interval, app: NotificationCenter(), system: NotificationCenter(), settle: .milliseconds(10))
    }

    /// ItemImageValidity following this rig's Screen Recording grant, counting deletions instead of deleting.
    func watchImageValidity() -> Removals {
        let removals = Removals()
        let screenRecording = permissions.screenRecording
        let suite = "PermissionWatchTests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        removals.suite = suite
        removals.task = ItemImageValidity.watch(
            initial: .init(screenRecording: screenRecording.hasPermission, usesAppIcons: false),
            changes: Observations { ItemImageValidity.Inputs(screenRecording: screenRecording.hasPermission, usesAppIcons: false) },
            store: store
        ) { removals.removals += 1 }
        return removals
    }
}
