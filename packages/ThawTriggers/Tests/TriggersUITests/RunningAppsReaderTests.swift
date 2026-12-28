//
//  RunningAppsReaderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import ThawTriggers
import TriggersCore

/// A listed process that counts how often it is asked anything, each of which could be a round trip to LaunchServices.
private final class ListedApp: NSRunningApplication, @unchecked Sendable {
    var pid: pid_t
    var bundle: String?
    var ended = false
    private(set) var asked = 0

    init(_ bundle: String?, pid: pid_t = getpid()) {
        self.pid = pid
        self.bundle = bundle
        super.init()
    }

    override var processIdentifier: pid_t { asked += 1; return pid }
    override var bundleIdentifier: String? { asked += 1; return bundle }
    override var isTerminated: Bool { asked += 1; return ended }
}

/// The running list and the kernel's process table: when the process with each ID started.
@MainActor
private final class FakeMac {
    var apps: [ListedApp] = []
    var started: [pid_t: UInt64] = [:]
    private(set) lazy var reader = RunningAppsReader(list: { [unowned self] in apps }, startTime: { [unowned self] in started[$0] })

    @discardableResult
    func start(_ pid: pid_t, _ bundle: String?, at time: UInt64 = 1) -> ListedApp {
        let app = ListedApp(bundle, pid: pid)
        apps.append(app)
        started[pid] = time
        return app
    }

    /// What asking every app says, which is how the list was read before.
    var askingEveryApp: Set<String> {
        Set(apps.compactMap { $0.ended ? nil : $0.bundle })
    }

    var asked: Int {
        apps.reduce(0) { $0 + $1.asked }
    }
}

@MainActor
@Suite("Which apps are running, without asking known ones again")
struct RunningAppsReaderTests {
    @Test("Among 1,000 processes, an app switch asks only those without a bundle ID, and a start also the new app")
    func onlyNewAppsAreAsked() {
        let mac = FakeMac()
        for pid in pid_t(1) ... 1_000 {
            mac.start(pid, pid <= 100 ? nil : "com.example.app\(pid)")
        }
        #expect(mac.reader.bundleIdentifiers() == mac.askingEveryApp)
        #expect(mac.asked == 100 + 900 * 3, "each app is asked its bundle ID, whether it ended and its process ID")

        var before = mac.asked
        #expect(mac.reader.bundleIdentifiers() == mac.askingEveryApp)
        #expect(mac.asked - before == 100)

        before = mac.asked
        mac.start(2_000, "com.example.new")
        #expect(mac.reader.bundleIdentifiers() == mac.askingEveryApp)
        #expect(mac.asked - before == 100 + 3)
    }

    @Test("An app that was killed is gone from the next read, whether or not it is still listed")
    func killedAppIsGone() {
        let mac = FakeMac()
        mac.start(10, "com.example.stays")
        let killed = mac.start(11, "com.example.killed")
        let unlisted = mac.start(12, "com.example.unlisted")
        _ = mac.reader.bundleIdentifiers()
        killed.ended = true
        mac.started[11] = nil
        mac.started[12] = nil
        mac.apps.removeAll { $0 === unlisted }
        #expect(mac.reader.bundleIdentifiers() == ["com.example.stays"])
        #expect(mac.reader.bundleIdentifiers() == ["com.example.stays"], "and it doesn't come back")
    }

    @Test("LaunchServices still decides when an app has ended, as before")
    func launchServicesDecidesThatAnAppEnded() {
        let mac = FakeMac()
        let app = mac.start(10, "com.example.app")
        _ = mac.reader.bundleIdentifiers()
        mac.started[10] = nil
        #expect(mac.reader.bundleIdentifiers() == ["com.example.app"])
        app.ended = true
        #expect(mac.reader.bundleIdentifiers().isEmpty)
    }

    @Test("A reused process ID is another app, even while the old one is still listed")
    func reusedProcessID() {
        let mac = FakeMac()
        let old = mac.start(10, "com.example.old", at: 1)
        _ = mac.reader.bundleIdentifiers()
        old.ended = true
        mac.start(10, "com.example.new", at: 2)
        #expect(mac.reader.bundleIdentifiers() == ["com.example.new"])
    }

    @Test("An app whose process macOS ended and started again under the same object is followed to its new process")
    func processIDChangesUnderTheSameObject() {
        let mac = FakeMac()
        let app = mac.start(10, "com.example.app")
        _ = mac.reader.bundleIdentifiers()
        app.pid = -1 // automatic termination leaves the app listed with no process
        mac.started[10] = nil
        #expect(mac.reader.bundleIdentifiers() == ["com.example.app"])
        app.pid = 20
        mac.started[20] = 5
        _ = mac.reader.bundleIdentifiers()
        app.ended = true
        mac.started[20] = nil
        #expect(mac.reader.bundleIdentifiers().isEmpty)
    }

    @Test("A bundle ID that arrives late is picked up however late it is, and then no longer asked for")
    func lateBundleIdentifier() {
        let mac = FakeMac()
        let app = mac.start(10, nil)
        for _ in 0 ..< 500 {
            #expect(mac.reader.bundleIdentifiers().isEmpty)
        }
        app.bundle = "com.example.late"
        #expect(mac.reader.bundleIdentifiers() == ["com.example.late"])
        let asked = app.asked
        #expect(mac.reader.bundleIdentifiers() == ["com.example.late"])
        #expect(app.asked == asked)
    }

    @Test("An app the kernel won't describe is asked every time, as before")
    func appTheKernelWontDescribe() {
        let mac = FakeMac()
        let app = mac.start(10, "com.example.other-user")
        mac.started[10] = nil
        #expect(mac.reader.bundleIdentifiers() == ["com.example.other-user"])
        app.ended = true
        #expect(mac.reader.bundleIdentifiers().isEmpty)
    }

    @Test("An app that quit isn't kept, nor is any once no trigger needs them")
    func nothingIsKeptAfterAQuit() {
        let mac = FakeMac()
        weak var quit: ListedApp?
        weak var stays: ListedApp?
        autoreleasepool {
            quit = mac.start(10, "com.example.quit")
            stays = mac.start(11, "com.example.stays")
            _ = mac.reader.bundleIdentifiers()
            mac.apps.removeFirst()
            _ = mac.reader.bundleIdentifiers()
        }
        #expect(quit == nil)
        mac.apps.removeAll()
        #expect(stays != nil, "known from the last read")
        mac.reader.forget()
        #expect(stays == nil)
    }

    @Test("The same answers as asking every app, over random starts, quits, kills, reused IDs and late bundle IDs")
    func matchesAskingEveryApp() {
        var random = SeededGenerator(state: 218)
        let mac = FakeMac()
        for step in 1 ... 5_000 {
            switch Int.random(in: 0 ..< 10, using: &random) {
            case 0 ..< 4:
                // Few IDs, so they are reused, as an ID can be while its last process is still listed.
                let pid = pid_t.random(in: 1 ... 60, using: &random)
                if mac.started[pid] == nil {
                    let bundle = Bool.random(using: &random) ? "com.example.\(Int.random(in: 0 ..< 30, using: &random))" : nil
                    mac.start(pid, bundle, at: UInt64(step))
                }
            case 4 ..< 7:
                // It ends, and the list may let go of it only later.
                if let app = mac.apps.filter({ !$0.ended }).randomElement(using: &random) {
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
            #expect(mac.reader.bundleIdentifiers() == mac.askingEveryApp, "step \(step)")
        }
    }

    @Test("The kernel says when a process started, and nothing for one that has ended, reaped or not")
    func kernelStartTime() throws {
        let own = try #require(RunningAppsReader.kernelStartTime(getpid()))
        #expect(RunningAppsReader.kernelStartTime(getpid()) == own)
        #expect(RunningAppsReader.kernelStartTime(-1) == nil)

        var child: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("sleep"), strdup("30"), nil]
        defer { arguments.forEach { free($0) } }
        try #require(posix_spawn(&child, "/bin/sleep", nil, nil, &arguments, nil) == 0)
        #expect(RunningAppsReader.kernelStartTime(child) != nil)
        kill(child, SIGKILL)
        // Waits for it to end without reaping it.
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == 0)
        #expect(kill(child, 0) == 0, "a process not yet reaped still takes signals")
        #expect(RunningAppsReader.kernelStartTime(child) == nil)
        waitpid(child, nil, 0)
        #expect(RunningAppsReader.kernelStartTime(child) == nil)
    }
}

@MainActor
@Suite("The apps the Triggers module reports")
struct AppSourceTests {
    @MainActor
    private final class Listed {
        var apps: [ListedApp] = []
    }

    private func sources(_ listed: Listed) -> SystemTriggerSources {
        SystemTriggerSources(hostFocusNotifications: [], runningApps: RunningAppsReader(list: { listed.apps })) { _ in }
    }

    @Test("An app switch still notices what started and quit, and asks nothing of the apps already known")
    func appSwitch() {
        let listed = Listed()
        listed.apps = [ListedApp("com.example.one"), ListedApp("com.example.two")]
        let sources = sources(listed)
        var environment = TriggerEnvironment()
        var reports = 0
        sources.report = { $0(&environment); reports += 1 }
        sources.configure(SourceNeeds(kinds: [.apps]))
        #expect(environment.runningApps == ["com.example.one", "com.example.two"])
        let asked = listed.apps.map(\.asked)

        func appSwitched() {
            let before = reports
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            #expect(reports > before, "the notice was heard")
        }
        appSwitched()
        #expect(environment.runningApps == ["com.example.one", "com.example.two"])
        #expect(listed.apps.map(\.asked) == asked)

        listed.apps.removeLast()
        listed.apps.append(ListedApp("com.example.three"))
        appSwitched()
        #expect(environment.runningApps == ["com.example.one", "com.example.three"])
    }

    @Test("Once no trigger needs the apps, none is kept")
    func nothingIsKeptWhenNotNeeded() {
        let listed = Listed()
        weak var app: ListedApp?
        var environment = TriggerEnvironment()
        let sources = sources(listed)
        sources.report = { $0(&environment) }
        autoreleasepool {
            listed.apps = [ListedApp("com.example.one")]
            app = listed.apps.first
            sources.configure(SourceNeeds(kinds: [.apps]))
            #expect(environment.runningApps == ["com.example.one"])
            sources.configure(SourceNeeds())
            listed.apps = []
        }
        #expect(environment.runningApps == nil)
        #expect(app == nil)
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
