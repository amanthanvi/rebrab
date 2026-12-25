//
//  AppSourceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
import ThawModuleKit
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

@MainActor
@Suite("The apps the Triggers module reports")
struct AppSourceTests {
    @MainActor
    private final class Listed {
        var apps: [ListedApp] = []
        private(set) var listChanged: (@Sendable () -> Void)?

        func watch(_ onChange: @escaping @Sendable () -> Void) -> @MainActor () -> Void {
            listChanged = onChange
            return { [weak self] in self?.listChanged = nil }
        }
    }

    private func sources(_ listed: Listed) -> SystemTriggerSources {
        SystemTriggerSources(hostFocusNotifications: [], runningApps: RunningAppList(list: { listed.apps }, watch: listed.watch)) { _ in }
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

    @Test("A start is heard while a trigger needs the apps, not after the last one is removed, and again once one is added")
    func heardAgainAfterTheLastTriggerWasRemoved() async {
        let listed = Listed()
        listed.apps = [ListedApp("com.example.one")]
        let sources = sources(listed)
        var environment = TriggerEnvironment()
        sources.report = { $0(&environment) }
        func start(_ bundle: String) async {
            listed.apps.append(ListedApp(bundle))
            listed.listChanged?()
            for _ in 0 ..< 100 { await Task.yield() }
        }
        sources.configure(SourceNeeds(kinds: [.apps]))
        await start("com.example.two")
        #expect(environment.runningApps == ["com.example.one", "com.example.two"])
        sources.configure(SourceNeeds())
        #expect(listed.listChanged == nil)
        await start("com.example.three")
        #expect(environment.runningApps == nil)
        sources.configure(SourceNeeds(kinds: [.apps]))
        await start("com.example.four")
        #expect(environment.runningApps == ["com.example.one", "com.example.two", "com.example.three", "com.example.four"])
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
