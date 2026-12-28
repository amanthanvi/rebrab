//
//  AdapterSupervisorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying
import Testing

@MainActor
@Suite("AdapterSupervisor")
struct AdapterSupervisorTests {
    private let command = AdapterCommand(executable: "/usr/bin/true", arguments: [], environment: [:])
    /// A clock that stands still, for tests whose child answers: a slow run can't pass the startup deadline.
    private let stopped: @Sendable () -> ContinuousClock.Instant = { [now = ContinuousClock.now] in now }

    @Test func startLaunchesOneChild() {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)

        supervisor.start()
        supervisor.start()

        #expect(launcher.children.count == 1)
        #expect(launcher.commands == [command])
        #expect(supervisor.state == .running(launcher.children[0].pid))
    }

    @Test func nothingRunsBeforeStart() {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)

        supervisor.systemDidWake()
        supervisor.stop()

        #expect(launcher.children.isEmpty)
        #expect(supervisor.state == .idle)
    }

    @Test func retriesAfterOneTwoFourAndEightSecondsThenGivesUp() async {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule)
        var states: [AdapterSupervisor.State] = []
        supervisor.onStateChange = { states.append($0) }

        supervisor.start()
        for attempt in 1 ... 5 {
            #expect(launcher.children.count == attempt)
            launcher.children[attempt - 1].finish(.signaled(SIGSEGV))
            await settle()
            if attempt < 5 {
                schedule.fireRetries()
            }
        }

        #expect(schedule.retryDelays == [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
        #expect(supervisor.state == .gaveUp)
        #expect(supervisor.failures == 5)
        #expect(states.last == .gaveUp)
        #expect(schedule.pendingRetries == 0)
        #expect(launcher.children.count == AdapterSupervisor.maxTries)
    }

    @Test func aChildThatCantStartIsAFailedTry() {
        let launcher = FakeLauncher()
        launcher.error = AdapterLaunchError(code: ENOENT)
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule)

        supervisor.start()
        #expect(supervisor.state == .waitingToRetry(.seconds(1)))
        for _ in 1 ... 4 {
            schedule.fireRetries()
        }

        #expect(launcher.attempts == 5)
        #expect(supervisor.state == .gaveUp)
        #expect(schedule.retryDelays == AdapterSupervisor.retryDelays)
    }

    @Test func aCleanExitWhileWantedIsStillAFailure() async {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)

        supervisor.start()
        launcher.children[0].finish(.exited(0))
        await settle()

        #expect(supervisor.failures == 1)
        #expect(supervisor.state == .waitingToRetry(.seconds(1)))
    }

    @Test func stopEndsTheChildAndAnyPendingRetry() async {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule)

        supervisor.start()
        supervisor.stop()
        #expect(launcher.children[0].stopCount == 1)
        #expect(supervisor.state == .idle)

        supervisor.start()
        launcher.children[1].finish(.exited(1))
        await settle()
        #expect(schedule.pendingRetries == 1)
        supervisor.stop()

        #expect(schedule.pendingRetries == 0)
        schedule.fireRetries()
        #expect(launcher.children.count == 2)
        #expect(supervisor.state == .idle)
        #expect(supervisor.failures == 0)
    }

    @Test func anExitAfterStopIsIgnored() async {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule)

        supervisor.start()
        supervisor.stop()
        supervisor.start()
        launcher.children[0].finish(.signaled(SIGTERM))
        await settle()

        #expect(supervisor.state == .running(launcher.children[1].pid))
        #expect(supervisor.failures == 0)
        #expect(schedule.pendingRetries == 0)
    }

    @Test func sleepStopsTheChildWithoutAFailureAndWakeStartsAnother() async {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)

        supervisor.start()
        supervisor.systemWillSleep()
        #expect(launcher.children[0].stopCount == 1)
        #expect(supervisor.state == .suspended)
        launcher.children[0].finish(.exited(0))
        await settle()
        #expect(supervisor.failures == 0)

        supervisor.systemDidWake()
        #expect(launcher.children.count == 2)
        #expect(supervisor.state == .running(launcher.children[1].pid))
    }

    @Test func sleepCancelsAPendingRetryAndWakeTriesAtOnce() async {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule)

        supervisor.start()
        launcher.children[0].finish(.exited(1))
        await settle()
        supervisor.systemWillSleep()
        #expect(schedule.pendingRetries == 0)
        #expect(supervisor.state == .suspended)

        supervisor.systemDidWake()
        #expect(launcher.children.count == 2)
        #expect(supervisor.failures == 1)
    }

    @Test func startDuringSleepWaitsForWake() {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)

        supervisor.systemWillSleep()
        supervisor.start()
        #expect(launcher.children.isEmpty)
        #expect(supervisor.state == .suspended)

        supervisor.systemDidWake()
        #expect(launcher.children.count == 1)
    }

    @Test func givingUpOutlastsSleepUntilTheNextStart() async {
        let launcher = FakeLauncher()
        launcher.error = AdapterLaunchError(code: EACCES)
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule)
        supervisor.start()
        for _ in 1 ... 4 {
            schedule.fireRetries()
        }
        #expect(supervisor.state == .gaveUp)

        supervisor.systemWillSleep()
        supervisor.systemDidWake()
        #expect(supervisor.state == .gaveUp)
        #expect(launcher.attempts == 5)

        launcher.error = nil
        supervisor.stop()
        supervisor.start()
        #expect(supervisor.state == .running(launcher.children[0].pid))
        #expect(supervisor.failures == 0)
    }

    @Test func linesArriveInOrderFromTheCurrentChildOnly() async {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(
            command: command, codeCheck: .skipped, launcher: launcher,
            schedule: ManualSchedule().schedule, monotonicNow: stopped
        )
        var lines: [String] = []
        supervisor.onLine = { lines.append(String(decoding: $0, as: UTF8.self)) }

        supervisor.start()
        launcher.children[0].emit("one")
        launcher.children[0].emit("two")
        await settle()
        supervisor.stop()
        launcher.children[0].emit("late")
        await settle()

        #expect(lines == ["one", "two"])
    }

    @Test func logsTheFirstFiveDiagnosticsOnly() async {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)
        var warnings: [String] = []
        supervisor.log = { level, message in
            if level == .warning { warnings.append(message) }
        }

        supervisor.start()
        for index in 1 ... 8 {
            launcher.children[0].diagnose("line \(index)")
        }
        await settle()

        #expect(warnings == (1 ... 5).map { _ in "adapter: an error line of 6 bytes" }, "only the length, never the text")
    }

    @Test func theDefaultScheduleRunsAfterTheDelayUnlessCancelled() async throws {
        var ran: [String] = []
        let cancel = AdapterSupervisor.afterDelay(.milliseconds(10)) { ran.append("cancelled") }
        cancel()
        let cancelPending = AdapterSupervisor.afterDelay(.milliseconds(20)) { ran.append("ran") }
        defer { cancelPending() }
        // The other fixture suites can occupy the main actor before either scheduled task starts.
        let deadline = ContinuousClock.now + .seconds(30)
        while ran.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The cancelled one was due first, so it would have run by now.
        #expect(ran == ["ran"])
    }

    @Test func aFailedCodeCheckIsAFailedTryAndLaunchesNothing() {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let checked = Counter()
        let check = AdapterCodeCheck { _ in
            checked.count += 1
            throw AdapterCodeCheckError(subject: "MediaRemoteAdapter.framework", reason: "failed its signature check (-67030)")
        }
        let supervisor = AdapterSupervisor(command: command, codeCheck: check, launcher: launcher, schedule: schedule.schedule)
        var errors: [String] = []
        supervisor.log = { level, message in
            if level == .error { errors.append(message) }
        }

        supervisor.start()
        #expect(supervisor.state == .waitingToRetry(.seconds(1)))
        for _ in 1 ... 4 {
            schedule.fireRetries()
        }

        #expect(checked.count == 5)
        #expect(launcher.attempts == 0)
        #expect(supervisor.state == .gaveUp)
        #expect(errors.first == "adapter code check failed: MediaRemoteAdapter.framework failed its signature check (-67030)")
    }

    @Test func theCodeCheckRunsBeforeEveryLaunch() async {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let checked = Counter()
        let check = AdapterCodeCheck { checkedCommand in
            #expect(checkedCommand == command)
            checked.count += 1
        }
        let supervisor = AdapterSupervisor(command: command, codeCheck: check, launcher: launcher, schedule: schedule.schedule)

        supervisor.start()
        launcher.children[0].finish(.exited(1))
        await settle()
        schedule.fireRetries()
        supervisor.systemWillSleep()
        supervisor.systemDidWake()

        #expect(checked.count == 3)
        #expect(launcher.children.count == 3)
    }

    @Test func tenHealthyMinutesClearTheFailureCount() async {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(
            command: command, codeCheck: .skipped, launcher: launcher,
            schedule: schedule.schedule, monotonicNow: stopped
        )

        supervisor.start()
        for index in 0 ..< 4 {
            launcher.children[index].finish(.signaled(SIGSEGV))
            await settle()
            schedule.fireRetries()
        }
        #expect(supervisor.failures == 4)
        #expect(schedule.pendingHealthyRuns == 0)
        launcher.children[4].emit(String(decoding: streamLine([:]), as: UTF8.self))
        await settle()
        #expect(schedule.pendingHealthyRuns == 1)

        schedule.fireHealthyRuns()
        #expect(supervisor.failures == 0)

        // Five more failures in a row are needed to give up again.
        for index in 4 ..< 8 {
            launcher.children[index].finish(.signaled(SIGSEGV))
            await settle()
            schedule.fireRetries()
        }
        #expect(supervisor.state == .running(launcher.children[8].pid))
        launcher.children[8].finish(.signaled(SIGSEGV))
        await settle()
        #expect(supervisor.state == .gaveUp)
        #expect(AdapterSupervisor.healthyRun == .seconds(600))
    }

    @Test func anInterruptedRunDoesNotClearTheCount() async {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule)

        supervisor.start()
        launcher.children[0].finish(.exited(1))
        await settle()
        #expect(schedule.pendingHealthyRuns == 0)
        schedule.fireRetries()
        supervisor.systemWillSleep()
        #expect(schedule.pendingHealthyRuns == 0)
        supervisor.systemDidWake()
        #expect(supervisor.failures == 1)

        supervisor.stop()
        #expect(schedule.pendingHealthyRuns == 0)
    }

    @Test func eachLaunchGetsItsOwnDiagnosticsAndTheLastLineBeforeAnExit() async {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule)
        var warnings: [String] = []
        supervisor.log = { level, message in
            if level == .warning { warnings.append(message) }
        }

        supervisor.start()
        for index in 1 ... 7 {
            launcher.children[0].diagnose("first \(index)")
        }
        launcher.children[0].finish(.exited(2))
        await settle()
        schedule.fireRetries()
        launcher.children[1].diagnose("second 1")
        await settle()

        #expect(warnings == (1 ... 5).map { _ in "adapter: an error line of 7 bytes" } + [
            "adapter's last error line: an error line of 7 bytes",
            "adapter ended unexpectedly (exit 2)",
            "adapter: an error line of 8 bytes",
        ])
    }

    @Test func linesAfterTheExitNeverReachOnLine() async {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(
            command: command, codeCheck: .skipped, launcher: launcher,
            schedule: ManualSchedule().schedule, monotonicNow: stopped
        )
        var lines: [String] = []
        supervisor.onLine = { lines.append(String(decoding: $0, as: UTF8.self)) }

        supervisor.start()
        launcher.children[0].emit("before")
        launcher.children[0].finish(.exited(1))
        // As after the readers' 1 s cap: something outside the group kept the pipe open.
        launcher.children[0].emit("after")
        await settle()

        #expect(lines == ["before"])
    }

    @Test func startAndStopAreLoggedAtNoticeWithThePid() async {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)
        var notices: [String] = []
        supervisor.log = { level, message in
            if level == .notice { notices.append(message) }
        }

        supervisor.start()
        supervisor.systemWillSleep()
        supervisor.systemDidWake()
        supervisor.stop()

        let first = launcher.children[0].pid
        let second = launcher.children[1].pid
        #expect(notices == [
            "adapter started, pid \(first)",
            "adapter stopped for sleep, pid \(first)",
            "adapter started, pid \(second)",
            "adapter stopped, pid \(second)",
        ])
    }

    @Test func aPassingCheckIsLoggedAtNoticeAndASkippedOneIsNot() {
        let launcher = FakeLauncher()
        let passing = AdapterCodeCheck(summary: "team 3SW53F7NYJ") { _ in }
        let checked = AdapterSupervisor(command: command, codeCheck: passing, launcher: launcher, schedule: ManualSchedule().schedule)
        let skipped = AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)
        var checkedNotices: [String] = []
        var skippedNotices: [String] = []
        checked.log = { level, message in if level == .notice { checkedNotices.append(message) } }
        skipped.log = { level, message in if level == .notice { skippedNotices.append(message) } }

        checked.start()
        skipped.start()

        #expect(checkedNotices.first == "adapter code check passed (team 3SW53F7NYJ)")
        #expect(!skippedNotices.contains { $0.contains("code check") })
    }

    @Test func aDroppedLineIsCountedAndReported() async {
        let launcher = FakeLauncher()
        let supervisor = AdapterSupervisor(
            command: command, codeCheck: .skipped, launcher: launcher,
            schedule: ManualSchedule().schedule, monotonicNow: stopped
        )
        var reported = 0
        supervisor.onDroppedLine = { reported += 1 }

        supervisor.start()
        launcher.children[0].dropLine()
        launcher.children[0].dropLine()
        await settle()

        #expect(supervisor.droppedLines == 2)
        #expect(reported == 2)
    }
}

/// Waits until every main-queue block enqueued before this call has run.
@MainActor
func settle() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

/// Holds scheduled work until a test fires it. The supervisor schedules two kinds: retries,
/// and the healthy-run timer, which has its own delay.
@MainActor
final class ManualSchedule {
    private var pending: [Int: (delay: Duration, work: @MainActor () -> Void)] = [:]
    private var next = 0
    private(set) var delays: [Duration] = []

    var retryDelays: [Duration] { delays.filter(Self.isRetry) }
    var pendingRetries: Int { pending.values.count { Self.isRetry($0.delay) } }
    var pendingHealthyRuns: Int { pending.values.count { $0.delay == AdapterSupervisor.healthyRun } }

    func schedule(_ delay: Duration, _ work: @escaping @MainActor () -> Void) -> AdapterCancel {
        next += 1
        let id = next
        delays.append(delay)
        pending[id] = (delay, work)
        return { [weak self] in self?.pending[id] = nil }
    }

    private static func isRetry(_ delay: Duration) -> Bool {
        delay != AdapterSupervisor.healthyRun && delay != AdapterSupervisor.startupTimeout
    }

    func fireRetries() {
        fire(where: Self.isRetry)
    }

    func firstWork(after delay: Duration) -> (@MainActor () -> Void)? {
        pending.values.first { $0.delay == delay }?.work
    }

    /// How many waits of exactly `delay` are pending, and firing only those.
    func pendingCount(_ delay: Duration) -> Int {
        pending.values.count { $0.delay == delay }
    }

    func fire(_ delay: Duration) {
        fire { $0 == delay }
    }

    func fireHealthyRuns() {
        fire { $0 == AdapterSupervisor.healthyRun }
    }

    private func fire(where matches: (Duration) -> Bool) {
        let due = pending.filter { matches($0.value.delay) }.sorted { $0.key < $1.key }
        for (id, _) in due {
            pending[id] = nil
        }
        for (_, entry) in due {
            entry.work()
        }
    }
}

final class FakeLauncher: AdapterLaunching, @unchecked Sendable {
    // Used only on the main actor, where the supervisor calls it.
    var children: [FakeChild] = []
    var commands: [AdapterCommand] = []
    var attempts = 0
    var error: AdapterLaunchError?

    func launch(_ command: AdapterCommand, events: AdapterChildEvents) throws -> any AdapterChild {
        attempts += 1
        if let error { throw error }
        commands.append(command)
        let child = FakeChild(pid: pid_t(1000 + children.count), events: events)
        children.append(child)
        return child
    }
}

final class FakeChild: AdapterChild, @unchecked Sendable {
    let pid: pid_t
    private let events: AdapterChildEvents
    private(set) var stopCount = 0

    init(pid: pid_t, events: AdapterChildEvents) {
        self.pid = pid
        self.events = events
    }

    func stop() {
        stopCount += 1
    }

    func finish(_ exit: AdapterExit) {
        events.exit(exit)
    }

    func emit(_ line: String) {
        events.line(Data(line.utf8))
    }

    func diagnose(_ text: String) {
        events.diagnostic(text)
    }

    func dropLine() {
        events.droppedLine()
    }
}

final class Counter: @unchecked Sendable {
    // Touched only on the main actor.
    var count = 0
}
