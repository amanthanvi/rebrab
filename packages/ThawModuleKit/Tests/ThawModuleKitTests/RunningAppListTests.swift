//
//  RunningAppListTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import ThawModuleKit

/// A listed process that counts how often it is asked anything, each of which would be a round trip to LaunchServices.
final class FakeApp: NSRunningApplication, @unchecked Sendable {
    var pid: pid_t
    var bundle: String?
    var ended = false
    private(set) var asked = 0

    init(_ pid: pid_t, _ bundle: String?) {
        self.pid = pid
        self.bundle = bundle
        super.init()
    }

    override var processIdentifier: pid_t { asked += 1; return pid }
    override var bundleIdentifier: String? { asked += 1; return bundle }
    override var isTerminated: Bool { asked += 1; return ended }
}

/// A running list's changes, sent by hand, and how often they were registered for.
@MainActor
private final class ListChanges {
    private(set) var registrations = 0
    private var onChange: (@Sendable () -> Void)?

    var isWatched: Bool {
        onChange != nil
    }

    func watch(_ onChange: @escaping @Sendable () -> Void) -> @MainActor () -> Void {
        registrations += 1
        self.onChange = onChange
        return { [weak self] in self?.onChange = nil }
    }

    func post() {
        onChange?()
    }
}

@MainActor
@Suite("The running list, without asking known processes again")
struct RunningAppListTests {
    private typealias Process = RunningApplicationsWatcher.Process

    /// The running list and the kernel's process table: when the process with each ID started.
    @MainActor
    private final class Mac {
        var apps: [FakeApp] = []
        var started: [pid_t: UInt64] = [:]
        var lists = 0
        /// The list's changes, sent by hand, so that nothing the real Mac does reaches a test.
        let changes = ListChanges()
        private(set) lazy var running = RunningAppList(
            list: { [unowned self] in lists += 1; return apps },
            startTime: { [unowned self] in started[$0] },
            watch: changes.watch
        )
        /// Processes are remembered only while someone observes the list.
        var observation: RunningAppList.Observation?

        init(observed: Bool = true) {
            if observed { observation = running.observe { /* Only keeps the list observed. */ } }
        }

        func read() -> Set<Process> {
            Set(running.apps().map { Process(pid: $0.pid, bundleIdentifier: $0.bundleIdentifier) })
        }

        @discardableResult
        func start(_ pid: pid_t, _ bundle: String?, at time: UInt64 = 1) -> FakeApp {
            let app = FakeApp(pid, bundle)
            apps.append(app)
            started[pid] = time
            return app
        }

        /// What the list said before this reader: every process asked everything.
        func asBefore() -> Set<Process> {
            Set(apps.filter { !$0.ended }.map { Process(pid: $0.pid, bundleIdentifier: $0.bundle) })
        }

        var asked: Int {
            apps.reduce(0) { $0 + $1.asked }
        }
    }

    @Test("One start among 1,000 processes asks only the new one, and those without a bundle ID for one")
    func onlyNewProcessesAreAsked() {
        let mac = Mac()
        for pid in pid_t(1) ... 1_000 {
            mac.start(pid, pid <= 100 ? nil : "com.example.app\(pid)")
        }
        #expect(mac.read() == mac.asBefore())
        let first = mac.asked
        #expect(first == 3_000, "every process is asked whether it ended, its ID and its bundle ID")

        mac.start(2_000, "com.example.new")
        #expect(mac.read() == mac.asBefore())
        #expect(mac.asked - first == 100 + 3)
    }

    @Test("A process killed outright is gone from the next read, whether or not it is still listed")
    func killedProcessIsGone() {
        let mac = Mac()
        let stays = mac.start(10, "com.example.stays")
        let killed = mac.start(11, "com.example.killed")
        let unlisted = mac.start(12, "com.example.unlisted")
        _ = mac.read()
        killed.ended = true
        mac.started[11] = nil
        mac.started[12] = nil
        mac.apps.removeAll { $0 === unlisted }
        #expect(mac.read() == [Process(pid: 10, bundleIdentifier: "com.example.stays")])
        #expect(mac.read() == mac.asBefore(), "and it doesn't come back")
        _ = stays
    }

    @Test("A process the kernel no longer has is reported ended only once LaunchServices says so, as before")
    func launchServicesDecidesThatAProcessEnded() {
        let mac = Mac()
        let app = mac.start(10, "com.example.app")
        _ = mac.read()
        mac.started[10] = nil
        #expect(mac.read() == [Process(pid: 10, bundleIdentifier: "com.example.app")])
        app.ended = true
        #expect(mac.read().isEmpty)
    }

    @Test("Should LaunchServices know first that a process ended, it goes with the change that takes it off the list")
    func launchServicesKnowsFirst() {
        let mac = Mac()
        let app = mac.start(10, "com.example.app")
        _ = mac.read()
        app.ended = true
        // Another process starts before the list lets go of the first, which the kernel still has.
        mac.start(11, "com.example.other")
        #expect(mac.read() == [Process(pid: 10, bundleIdentifier: "com.example.app"), Process(pid: 11, bundleIdentifier: "com.example.other")])
        mac.apps.removeAll { $0 === app }
        #expect(mac.read() == [Process(pid: 11, bundleIdentifier: "com.example.other")])
    }

    @Test("A reused process ID is another process, even while the old one is still listed")
    func reusedProcessID() {
        let mac = Mac()
        let old = mac.start(10, "com.example.old", at: 1)
        _ = mac.read()
        old.ended = true
        mac.start(10, "com.example.new", at: 2)
        #expect(mac.read() == [Process(pid: 10, bundleIdentifier: "com.example.new")])
        mac.apps.removeAll { $0 === old }
        #expect(mac.read() == [Process(pid: 10, bundleIdentifier: "com.example.new")])
    }

    @Test("An app that macOS ended and started again under the same object has its new process ID")
    func processIDChangesUnderTheSameObject() {
        let mac = Mac()
        let app = mac.start(10, "com.example.app")
        _ = mac.read()
        // Automatic termination leaves the app listed with no process.
        app.pid = -1
        mac.started[10] = nil
        #expect(mac.read() == [Process(pid: -1, bundleIdentifier: "com.example.app")])
        app.pid = 20
        mac.started[20] = 5
        #expect(mac.read() == [Process(pid: 20, bundleIdentifier: "com.example.app")])
    }

    @Test("A bundle ID that arrives late is picked up however late it is, and then no longer asked for")
    func lateBundleIdentifier() {
        let mac = Mac()
        let app = mac.start(10, nil)
        for _ in 0 ..< 500 {
            #expect(mac.read() == [Process(pid: 10, bundleIdentifier: nil)])
        }
        app.bundle = "com.example.late"
        #expect(mac.read() == [Process(pid: 10, bundleIdentifier: "com.example.late")])
        let asked = app.asked
        #expect(mac.read() == [Process(pid: 10, bundleIdentifier: "com.example.late")])
        #expect(app.asked == asked)
    }

    @Test("A process the kernel won't describe is asked every time, as before")
    func processTheKernelWontDescribe() {
        let mac = Mac()
        let app = mac.start(10, "com.example.other-user")
        mac.started[10] = nil
        #expect(mac.read() == mac.asBefore())
        app.ended = true
        #expect(mac.read().isEmpty)
    }

    @Test("A process that quit isn't kept, nor is any once nobody observes the list")
    func nothingIsKeptAfterAQuit() {
        let mac = Mac()
        weak var quit: FakeApp?
        weak var stays: FakeApp?
        autoreleasepool {
            quit = mac.start(10, "com.example.quit")
            stays = mac.start(11, "com.example.stays")
            _ = mac.read()
            mac.apps.removeFirst()
            _ = mac.read()
        }
        #expect(quit == nil)
        mac.apps.removeAll()
        #expect(stays != nil, "known from the last read")
        mac.observation = nil
        #expect(stays == nil)
    }

    @Test("While nobody observes the list, nothing is kept and every process is asked")
    func nothingIsKeptUnobserved() {
        let mac = Mac(observed: false)
        weak var app: FakeApp?
        autoreleasepool {
            app = mac.start(10, "com.example.app")
            _ = mac.read()
            _ = mac.read()
            #expect(app?.asked == 6)
            mac.apps.removeAll()
        }
        #expect(app == nil)
    }

    @Test("Everyone who observes a change shares one reading of the list, in the order they came")
    func oneReadingPerChange() {
        let mac = Mac(observed: false)
        mac.start(10, "com.example.app")
        mac.start(11, nil)
        var told: [String] = []
        let observations = ["first", "second", "third"].map { name in
            mac.running.observe {
                told.append(name)
                #expect(mac.running.apps().count == 2)
                #expect(mac.running.apps().count == 2)
            }
        }
        mac.running.tellObservers()
        #expect(told == ["first", "second", "third"])
        #expect(mac.lists == 1)
        #expect(mac.asked == 6)
        // Afterwards a read is a new one.
        mac.start(12, "com.example.new")
        #expect(mac.read().count == 3)
        withExtendedLifetime(observations) { /* Observing until here. */ }
    }

    @Test("Each change is told on its own, on the main actor's next turn, also when two come at once")
    func eachChangeIsTold() async {
        let mac = Mac(observed: false)
        var seen: [Int] = []
        let observation = mac.running.observe { seen.append(mac.running.apps().count) }
        mac.start(10, "com.example.one")
        mac.changes.post()
        mac.start(11, "com.example.two")
        mac.changes.post()
        #expect(seen.isEmpty, "not inside the notice")
        for _ in 0 ..< 100 { await Task.yield() }
        #expect(seen == [2, 2])
        withExtendedLifetime(observation) { /* Observing until here. */ }
    }

    @Test("All observers share one registration, which ends with the last of them and begins again with the next")
    func oneRegistration() async {
        let mac = Mac(observed: false)
        #expect(mac.changes.registrations == 0, "nothing is watched before someone observes")
        var told = 0
        var first: RunningAppList.Observation? = mac.running.observe { told += 1 }
        let second = mac.running.observe { told += 1 }
        #expect(mac.changes.registrations == 1 && mac.changes.isWatched)
        mac.changes.post()
        for _ in 0 ..< 100 { await Task.yield() }
        #expect(told == 2)

        first = nil
        #expect(mac.changes.isWatched, "one is still there")
        mac.changes.post()
        for _ in 0 ..< 100 { await Task.yield() }
        #expect(told == 3)

        // Word of a change that is on its way as the last one stops reaches nobody.
        mac.changes.post()
        second.stop()
        second.stop()
        #expect(!mac.changes.isWatched)
        for _ in 0 ..< 100 { await Task.yield() }
        #expect(told == 3)

        first = mac.running.observe { told += 1 }
        #expect(mac.changes.registrations == 2 && mac.changes.isWatched)
        mac.changes.post()
        for _ in 0 ..< 100 { await Task.yield() }
        #expect(told == 4)
        withExtendedLifetime(first) { /* Observing until here. */ }
    }

    /// What key-value observers of NSWorkspace's list are sent as it changes.
    private func postWorkspaceChange() {
        NSWorkspace.shared.willChangeValue(for: \.runningApplications)
        NSWorkspace.shared.didChangeValue(for: \.runningApplications)
    }

    @Test("Left to itself, it watches NSWorkspace's list")
    func watchesTheWorkspace() async {
        var told = 0
        let running = RunningAppList(list: { [] })
        let observation = running.observe { told += 1 }
        postWorkspaceChange()
        for _ in 0 ..< 100 where told == 0 { await Task.yield() }
        #expect(told > 0)
        observation.stop()
        let before = told
        postWorkspaceChange()
        for _ in 0 ..< 100 { await Task.yield() }
        #expect(told == before)
    }

    @Test("A change told while another is still being told has a reading of its own, which the rest of the first then share")
    func changeInsideAChange() {
        let mac = Mac(observed: false)
        mac.start(10, "com.example.one")
        var counts: [Int] = []
        let first = mac.running.observe {
            counts.append(mac.running.apps().count)
            guard mac.apps.count == 1 else { return }
            mac.start(11, "com.example.two")
            mac.running.tellObservers()
        }
        let second = mac.running.observe { counts.append(mac.running.apps().count) }
        mac.running.tellObservers()
        #expect(counts == [1, 2, 2, 2])
        withExtendedLifetime((first, second)) { /* Observing until here. */ }
    }

    @Test("One that stopped isn't told, not even of a change it was stopped in, and one that joined in it waits for the next")
    func stoppingAndJoiningInAChange() {
        let mac = Mac(observed: false)
        var told: [String] = []
        var second: RunningAppList.Observation?
        var joined: RunningAppList.Observation?
        let first = mac.running.observe {
            told.append("first")
            second?.stop()
            if joined == nil { joined = mac.running.observe { told.append("joined") } }
        }
        second = mac.running.observe { told.append("second") }
        mac.running.tellObservers()
        #expect(told == ["first"])
        mac.running.tellObservers()
        #expect(told == ["first", "first", "joined"])
        first.stop()
        joined = nil // letting go of it stops it too
        mac.running.tellObservers()
        #expect(told.count == 3)
    }

    @Test("The same answers as asking every process, over random starts, quits, kills, reused IDs and late bundle IDs")
    func matchesAskingEveryProcess() {
        var random = SeededGenerator(state: 1)
        let mac = Mac()
        var clock: UInt64 = 1
        for step in 0 ..< 5_000 {
            clock += 1
            switch Int.random(in: 0 ..< 10, using: &random) {
            case 0 ..< 4:
                // Few IDs, so they are reused, as an ID can be while its last process is still listed.
                let pid = pid_t.random(in: 1 ... 60, using: &random)
                if mac.started[pid] == nil {
                    mac.start(pid, Bool.random(using: &random) ? "com.example.\(Int.random(in: 0 ..< 5, using: &random))" : nil, at: clock)
                }
            case 4 ..< 7:
                // It ends for the kernel and LaunchServices alike, and the list lets go of it now or later. When only one of them
                // knows is tested on its own.
                if let app = mac.apps.filter({ !$0.ended && mac.started[$0.pid] != nil }).randomElement(using: &random) {
                    mac.started[app.pid] = nil
                    app.ended = true
                    if Bool.random(using: &random) { mac.apps.removeAll { $0 === app } }
                }
            case 7:
                mac.apps.removeAll(where: \.ended)
            case 8:
                mac.apps.filter { $0.bundle == nil }.randomElement(using: &random)?.bundle = "com.example.late"
            default:
                mac.apps.shuffle(using: &random)
            }
            #expect(mac.read() == mac.asBefore(), "step \(step)")
        }
    }

    @Test("The kernel says when this process started, and nothing for one that has ended, reaped or not")
    func kernelStartTime() throws {
        #expect(RunningAppList.kernelStartTime(getpid()) != nil)
        #expect(RunningAppList.kernelStartTime(getpid()) == RunningAppList.kernelStartTime(getpid()))
        #expect(RunningAppList.kernelStartTime(-1) == nil)

        var child: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("sleep"), strdup("30"), nil]
        defer { arguments.forEach { free($0) } }
        try #require(posix_spawn(&child, "/bin/sleep", nil, nil, &arguments, nil) == 0)
        #expect(RunningAppList.kernelStartTime(child) != nil)
        kill(child, SIGKILL)
        // Waits for it to end without reaping it.
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == 0)
        #expect(kill(child, 0) == 0, "a process not yet reaped still takes signals")
        #expect(RunningAppList.kernelStartTime(child) == nil)
        waitpid(child, nil, 0)
        #expect(RunningAppList.kernelStartTime(child) == nil)
    }
}

/// The same sequence on every run (SplitMix64).
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
