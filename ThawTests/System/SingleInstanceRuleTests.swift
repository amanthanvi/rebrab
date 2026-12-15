//
//  SingleInstanceRuleTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The rule that keeps a second copy of Thaw from launching unnoticed.
@Suite("Single instance rule")
struct SingleInstanceRuleTests {
    private typealias Rule = SingleInstanceRule
    private typealias Process = SingleInstanceRule.RunningProcess

    private static let ownPID: pid_t = 500

    private func process(
        _ bundle: String?,
        pid: pid_t,
        parent: pid_t? = 1,
        name: String? = nil,
        terminated: Bool = false
    ) -> Process {
        Process(
            processIdentifier: pid,
            parentProcessIdentifier: parent,
            bundleIdentifier: bundle,
            localizedName: name,
            isTerminated: terminated
        )
    }

    private func decide(
        _ running: [Process],
        bundle: String? = "com.amanthanvi.rebrab",
        mode: Rule.LaunchMode = .app,
        lock: Rule.LockState = .acquired,
        relaunchedFrom: pid_t? = nil
    ) -> Rule.Decision {
        Rule.decide(
            ownProcessIdentifier: Self.ownPID,
            ownBundleIdentifier: bundle,
            launchMode: mode,
            lock: lock,
            relaunchedFrom: relaunchedFrom,
            running: running
        )
    }

    private func ask(_ others: [Process], lockHeldElsewhere: Bool = false) -> Rule.Decision {
        .ask(others: others, lockHeldElsewhere: lockHeldElsewhere)
    }

    private var ownProcess: Process {
        process("com.amanthanvi.rebrab", pid: Self.ownPID, name: "Rebrab")
    }

    @Test("The main app of every build counts, its parts and helpers do not")
    func thawAppBundles() {
        #expect(Rule.isThawApp(bundleIdentifier: "com.amanthanvi.rebrab"))
        #expect(Rule.isThawApp(bundleIdentifier: "com.amanthanvi.rebrab.dev"))
        #expect(Rule.isThawApp(bundleIdentifier: "com.example.fork", ownBundleIdentifier: "com.example.fork"))
        for part in [
            "com.amanthanvi.rebrab.MenuBarCaptureService",
            "com.amanthanvi.rebrab.dev.MenuBarCaptureService",
            "com.amanthanvi.rebrab.ThawControls",
            "com.amanthanvi.rebrab.dev.ThawControls",
            "com.amanthanvi.rebrab.tests",
            "com.amanthanvi.rebrab-test",
            "com.amanthanvi.rebrab.extra.timemachine",
            "com.amanthanvi.rebrab.dev.extra.focus",
            "com.amanthanvi.rebrab.",
            "com.amanthanvi.rebrabed",
            "com.surteesstudios.Bartender",
        ] {
            #expect(!Rule.isThawApp(bundleIdentifier: part), "\(part)")
        }
        #expect(!Rule.isThawApp(bundleIdentifier: nil))
    }

    @Test("Launch goes on when no other copy runs")
    func noOtherCopy() {
        let decision = decide([
            ownProcess,
            process("com.apple.finder", pid: 10, name: "Finder"),
            process(nil, pid: 11),
        ])
        #expect(decision == .proceed)
    }

    @Test("A release copy and a debug copy each count, from either side")
    func releaseAndDebugCopies() {
        let release = process("com.amanthanvi.rebrab", pid: 20, name: "Rebrab")
        let debug = process("com.amanthanvi.rebrab.dev", pid: 21, name: "Rebrab Debug")
        #expect(decide([ownProcess, debug]) == ask([debug]))
        #expect(decide([release], bundle: "com.amanthanvi.rebrab.dev") == ask([release]))
        #expect(decide([release, debug]) == ask([release, debug]))
    }

    @Test("The unsigned test build and the signed apps never count each other")
    func testBuildIsApart() {
        let test = process(Rule.testBundleIdentifier, pid: 22, name: "Rebrab Test")
        let release = process("com.amanthanvi.rebrab", pid: 20, name: "Rebrab")
        let debug = process("com.amanthanvi.rebrab.dev", pid: 21, name: "Rebrab Debug")
        #expect(Rule.testBundleIdentifier == "com.amanthanvi.rebrab-test")
        #expect(decide([test]) == .proceed)
        #expect(decide([test], bundle: "com.amanthanvi.rebrab.dev") == .proceed)
        #expect(decide([release, debug], bundle: Rule.testBundleIdentifier) == .proceed)
        #expect(decide([release, debug, test], bundle: Rule.testBundleIdentifier) == ask([test]))
    }

    @Test("A second copy of the same build counts")
    func sameBuildTwice() {
        let twin = process("com.amanthanvi.rebrab", pid: 30, name: "Rebrab")
        #expect(decide([ownProcess, twin]) == ask([twin]))
    }

    @Test("This copy's own Settings process is not another copy")
    func ownSettingsChild() {
        let settings = process("com.amanthanvi.rebrab", pid: 40, parent: Self.ownPID, name: "Rebrab")
        #expect(decide([ownProcess, settings]) == .proceed)
    }

    @Test("Another copy's Settings process is listed through its parent only")
    func otherCopysSettingsChild() {
        let other = process("com.amanthanvi.rebrab.dev", pid: 41, name: "Rebrab Debug")
        let settings = process("com.amanthanvi.rebrab.dev", pid: 42, parent: 41, name: "Rebrab Debug")
        #expect(decide([ownProcess, other, settings]) == ask([other]))
    }

    @Test("The Settings process skips the check, but a normal launch counts the copy that started it")
    func settingsProcessSeesItsParent() {
        let parent = process("com.amanthanvi.rebrab", pid: 50, name: "Rebrab")
        #expect(decide([parent], mode: .settingsProcess, lock: .heldElsewhere) == .proceed)
        #expect(decide([parent]) == ask([parent]))
    }

    @Test("A lock held by another process means another copy runs, even when no app shows it")
    func lockHeldElsewhere() {
        #expect(decide([ownProcess], lock: .heldElsewhere) == ask([], lockHeldElsewhere: true))
        let other = process("com.amanthanvi.rebrab.dev", pid: 55, name: "Rebrab Debug")
        #expect(decide([ownProcess, other], lock: .heldElsewhere) == ask([other], lockHeldElsewhere: true))
    }

    @Test("Without the lock file, the running apps alone decide")
    func lockUnavailable() {
        let other = process("com.amanthanvi.rebrab.dev", pid: 56, name: "Rebrab Debug")
        #expect(decide([ownProcess], lock: .unavailable) == .proceed)
        #expect(decide([ownProcess, other], lock: .unavailable) == ask([other]))
    }

    @Test("A copy found among the running apps counts even when this launch took the lock")
    func copyWithoutLock() {
        let older = process("com.amanthanvi.rebrab", pid: 57, name: "Rebrab")
        #expect(decide([ownProcess, older], lock: .acquired) == ask([older]))
    }

    @Test("A restart does not count the copy it replaces, or that copy's children")
    func relaunchOfSelf() {
        let old = process("com.amanthanvi.rebrab", pid: 60, name: "Rebrab")
        let oldSettings = process("com.amanthanvi.rebrab", pid: 61, parent: 60, name: "Rebrab")
        #expect(decide([ownProcess, old, oldSettings], relaunchedFrom: 60) == .proceed)
        #expect(decide([ownProcess, old], relaunchedFrom: 99) == ask([old]))
    }

    @Test("Processes that already quit are ignored")
    func terminatedIgnored() {
        let gone = process("com.amanthanvi.rebrab.dev", pid: 70, name: "Rebrab Debug", terminated: true)
        #expect(decide([ownProcess, gone]) == .proceed)
    }

    @Test("The capture service, the controls extension, helpers and the test bundle are ignored")
    func partsIgnored() {
        let decision = decide([
            ownProcess,
            process("com.amanthanvi.rebrab.MenuBarCaptureService", pid: 80),
            process("com.amanthanvi.rebrab.ThawControls", pid: 81),
            process("com.amanthanvi.rebrab.extra.timemachine", pid: 82),
            process("com.amanthanvi.rebrab.tests", pid: 83),
        ])
        #expect(decision == .proceed)
    }

    @Test("Only a normal app launch checks")
    func otherLaunchModesSkip() {
        let other = process("com.amanthanvi.rebrab.dev", pid: 90, name: "Rebrab Debug")
        for mode in [Rule.LaunchMode.testHost, .settingsProcess, .visibilityRecovery] {
            #expect(decide([other], mode: mode, lock: .heldElsewhere) == .proceed, "\(mode)")
        }
    }

    @Test("The prompt names one copy, several copies, or none")
    func wording() {
        let release = process("com.amanthanvi.rebrab", pid: 91, name: "Rebrab")
        let debug = process("com.amanthanvi.rebrab.dev", pid: 92, name: "Rebrab Debug")
        let twin = process("com.amanthanvi.rebrab", pid: 93, name: "Rebrab")
        #expect(Rule.Wording([]) == .unnamed)
        #expect(Rule.Wording([debug]) == .one("Rebrab Debug"))
        #expect(Rule.Wording([release, twin]) == .one("Rebrab"), "Two copies with one name read as one")
        #expect(Rule.Wording([release, debug]) == .several(["Rebrab", "Rebrab Debug"]))
    }

    @Test("The launch mode comes from the environment and arguments")
    func launchModes() {
        let app = "/Applications/Thaw.app/Contents/MacOS/Rebrab"
        #expect(Rule.launchMode(arguments: [app], environment: [:]) == .app)
        #expect(Rule.launchMode(arguments: [app], environment: ["XCTestConfigurationFilePath": "/x"]) == .testHost)
        #expect(Rule.launchMode(arguments: [app], environment: ["XCTestSessionIdentifier": "1"]) == .testHost)
        #expect(Rule.launchMode(arguments: [app, "--settings", "General"], environment: [:]) == .settingsProcess)
        #expect(Rule.launchMode(arguments: [app, "--recover-menu-bar-visibility"], environment: [:]) == .visibilityRecovery)
        #expect(Rule.launchMode(arguments: [app, "--settings", "General"], environment: ["XCTestBundlePath": "/x"]) == .testHost)
    }

    @Test("Signed Release ignores inherited XCTest variables while isolated test and Debug hosts keep working")
    func releaseIgnoresXCTestVariables() {
        let app = "/Applications/Rebrab.app/Contents/MacOS/Rebrab"
        for key in ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"] {
            let env = [key: "/tmp/inherited"]
            // Signed Release never bypasses single-instance admission or enters test hosting.
            #expect(Rule.launchMode(arguments: [app], environment: env, bundleIdentifier: Rule.baseBundleIdentifier, isDebugBuild: false) == .app)
            #expect(Rule.launchMode(arguments: [app], environment: env, bundleIdentifier: Rule.baseBundleIdentifier, isDebugBuild: true) == .app)
            #expect(!TestHosting.isActive(environment: env, bundleIdentifier: Rule.baseBundleIdentifier, isDebugBuild: false))
            #expect(Rule.launchMode(arguments: [app, "--settings", "General"], environment: env, bundleIdentifier: Rule.baseBundleIdentifier, isDebugBuild: false) == .settingsProcess)
            #expect(Rule.launchMode(arguments: [app, "--recover-menu-bar-visibility"], environment: env, bundleIdentifier: Rule.baseBundleIdentifier, isDebugBuild: false) == .visibilityRecovery)

            // Non-test Release builds also ignore XCTest variables.
            #expect(Rule.launchMode(arguments: [app], environment: env, bundleIdentifier: "com.amanthanvi.rebrab.dev", isDebugBuild: false) == .app)

            // Isolated unsigned test builds (Debug or Release) and Debug .dev test runs keep working.
            #expect(Rule.launchMode(arguments: [app], environment: env, bundleIdentifier: Rule.testBundleIdentifier, isDebugBuild: false) == .testHost)
            #expect(Rule.launchMode(arguments: [app], environment: env, bundleIdentifier: Rule.testBundleIdentifier, isDebugBuild: true) == .testHost)
            #expect(Rule.launchMode(arguments: [app], environment: env, bundleIdentifier: "com.amanthanvi.rebrab.dev", isDebugBuild: true) == .testHost)
        }
    }

    @Test("The test host is recognized")
    func liveTestHosting() {
        let info = ProcessInfo.processInfo
        #expect(Rule.launchMode(arguments: info.arguments, environment: info.environment) == .testHost)
    }

    @Test("The replaced process travels in the launch arguments")
    func relaunchArguments() {
        let arguments = ["Rebrab"] + Rule.relaunchArguments(replacing: 4321)
        #expect(Rule.relaunchedFrom(arguments: arguments) == 4321)
        #expect(Rule.relaunchedFrom(arguments: ["Rebrab"]) == nil)
        #expect(Rule.relaunchedFrom(arguments: ["Rebrab", "--relaunched-from"]) == nil)
        #expect(Rule.relaunchedFrom(arguments: ["Rebrab", "--relaunched-from", "x"]) == nil)
    }

    @Test("A restart passes on the testing write scope and the onboarding skip, and nothing else of this launch")
    func relaunchForwardsTestingArguments() {
        let launch = [
            "Rebrab", "-RebrabTestingWriteScope", "com.example.fixture", "-RebrabNotchCrashOnStart", "weather",
            "-RebrabSkipOnboardingForTesting", "YES", "-ApplePersistenceIgnoreState", "YES",
        ]
        let arguments = Rule.relaunchArguments(replacing: 4321, forwarding: launch)
        #if DEBUG
            #expect(arguments == [
                "--relaunched-from", "4321",
                "-RebrabTestingWriteScope", "com.example.fixture",
                "-RebrabSkipOnboardingForTesting", "YES",
            ])
            #expect(TestingWriteScope.parse(["Rebrab"] + arguments) == ["com.example.fixture"])
        #else
            #expect(arguments == ["--relaunched-from", "4321"])
        #endif
        #expect(Rule.relaunchedFrom(arguments: ["Rebrab"] + arguments) == 4321)
        #expect(Rule.relaunchArguments(replacing: 7, forwarding: ["Rebrab"]) == ["--relaunched-from", "7"])
        #expect(Rule.relaunchArguments(replacing: 7, forwarding: ["Rebrab", "-RebrabTestingWriteScope"]) == ["--relaunched-from", "7"])
    }

    @Test("A process without a name is shown by its bundle identifier")
    func displayNames() {
        #expect(process("com.amanthanvi.rebrab.dev", pid: 1, name: "Rebrab Debug").displayName == "Rebrab Debug")
        #expect(process("com.amanthanvi.rebrab.dev", pid: 1).displayName == "com.amanthanvi.rebrab.dev")
        #expect(process(nil, pid: 7).displayName == "7")
    }

    @Test("The kernel reports this process's parent and that it is running")
    func processTable() {
        let entry = ProcessTable.entry(for: getpid())
        #expect(entry?.parentProcessIdentifier == getppid())
        #expect(entry?.isZombie == false)
        #expect(ProcessTable.isRunning(getpid()))
        #expect(!ProcessTable.isRunning(pid_t.max))
    }
}
