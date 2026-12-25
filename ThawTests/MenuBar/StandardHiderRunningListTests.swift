//
//  StandardHiderRunningListTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
@testable import Thaw
import Testing
import ThawModuleKit

/// A listed process that counts how often it is asked its activation policy, which is a round trip to LaunchServices.
private nonisolated final class ListedApp: NSRunningApplication, @unchecked Sendable {
    let pid: pid_t
    let bundle: String?
    var policy: NSApplication.ActivationPolicy
    private(set) var policyAsked = 0

    init(_ pid: pid_t, _ bundle: String?, _ policy: NSApplication.ActivationPolicy) {
        self.pid = pid
        self.bundle = bundle
        self.policy = policy
        super.init()
    }

    override var processIdentifier: pid_t { pid }
    override var bundleIdentifier: String? { bundle }
    override var isTerminated: Bool { false }
    override var activationPolicy: NSApplication.ActivationPolicy {
        policyAsked += 1
        return policy
    }
}

/// An assertion that only records what it was asked to allow, and can fail or wait.
@MainActor
private final class RecordedAssessment: AssessmentControlling {
    struct Refused: Error {}

    private(set) var isActive = false
    private(set) var allowed: Set<String> = []
    private(set) var activations = 0
    var refusals = 0
    var holds = false
    private var held: CheckedContinuation<Void, Never>?

    var isWaiting: Bool { held != nil }

    func activate(allowedBundleIDs: [String], systemItems _: [AssessmentSystemItem], timeout _: TimeInterval) async throws {
        if holds { await withCheckedContinuation { held = $0 } }
        if refusals > 0 {
            refusals -= 1
            throw Refused()
        }
        activations += 1
        allowed = Set(allowedBundleIDs)
        isActive = true
    }

    func release() {
        holds = false
        held?.resume()
        held = nil
    }

    func invalidate() {
        isActive = false
        allowed = []
    }
}

@MainActor
@Suite("Standard hiding and the running list")
struct StandardHiderRunningListTests {
    /// The running list, and a hider that hides `hidden` and always allows `shown`.
    @MainActor
    private final class Bar {
        var apps = [
            ListedApp(1, "hidden", .accessory), ListedApp(2, "shown", .accessory), ListedApp(3, "regular", .regular),
            ListedApp(4, "helper", .prohibited), ListedApp(5, nil, .prohibited),
        ]
        var trusted = true
        let assessment = RecordedAssessment()
        private var listChanged: (@Sendable () -> Void)?
        /// Its changes are sent by `post()` alone, so an app that starts while a test runs doesn't count.
        private(set) lazy var running = RunningAppList(list: { [unowned self] in apps }, startTime: { UInt64($0) }, watch: { [unowned self] in
            listChanged = $0
            return { [weak self] in self?.listChanged = nil }
        })
        private(set) lazy var hider = StandardAllowListHider(assessment: assessment, runningApps: running, isTrusted: { [unowned self] in trusted })

        func apply(hidden: Set<String> = ["hidden"]) async throws {
            try await hider.apply(hidden: hidden, hiddenSystemItems: [], alwaysAllowed: ["shown"])
        }

        func post() {
            listChanged?()
        }

        /// Something started or quit, and whatever that set off has run.
        func change() async {
            post()
            for _ in 0 ..< 50 { await Task.yield() }
        }
    }

    @Test("A start that changes nothing asks each app whose policy matters once, no other app, and activates nothing")
    func unrelatedStartIsCheap() async throws {
        let bar = Bar()
        try await bar.apply()
        #expect(bar.assessment.allowed == ["shown", "regular"])
        let helper = ListedApp(6, "helper.two", .prohibited)
        bar.apps.append(helper)
        let before = bar.apps.map(\.policyAsked)
        await bar.change()
        #expect(zip(bar.apps, before).map { $0.policyAsked - $1 } == [0, 0, 1, 1, 0, 1], "not the hidden, the always allowed or the unnamed one")
        #expect(bar.assessment.activations == 1)
        bar.hider.stop()
    }

    @Test("An app that launches is allowed, and one that quits no longer is, even if a helper with its bundle ID stays")
    func launchAndQuit() async throws {
        let bar = Bar()
        try await bar.apply()
        // A helper of the same bundle ID runs already, so the ID alone isn't news.
        bar.apps.append(ListedApp(6, "app", .prohibited))
        await bar.change()
        #expect(bar.assessment.allowed == ["shown", "regular"])
        bar.apps.append(ListedApp(7, "app", .accessory))
        await bar.change()
        #expect(bar.assessment.allowed == ["shown", "regular", "app"])
        bar.apps.removeLast()
        await bar.change()
        #expect(bar.assessment.allowed == ["shown", "regular"])
        bar.hider.stop()
    }

    @Test("The assertion comes up as a hidden app launches and goes once it quits")
    func hiddenAppLaunchesAndQuits() async throws {
        let bar = Bar()
        let hidden = bar.apps.removeFirst()
        try await bar.apply()
        #expect(!bar.assessment.isActive)
        // Hidden whatever its policy is.
        hidden.policy = .prohibited
        bar.apps.append(hidden)
        await bar.change()
        #expect(bar.assessment.isActive && !bar.assessment.allowed.contains("hidden"))
        bar.apps.removeLast()
        await bar.change()
        #expect(!bar.assessment.isActive)
        bar.hider.stop()
    }

    @Test("A policy that changed while the app ran counts at the next change, whatever that is")
    func policyChangesWhileRunning() async throws {
        let bar = Bar()
        try await bar.apply()
        bar.apps[3].policy = .accessory
        bar.apps[2].policy = .prohibited
        bar.apps.append(ListedApp(6, nil, .prohibited))
        await bar.change()
        #expect(bar.assessment.allowed == ["shown", "helper"])
        bar.hider.stop()
    }

    @Test("An app that launches while an assertion is being activated is allowed by the next one")
    func launchDuringActivation() async throws {
        let bar = Bar()
        bar.assessment.holds = true
        let apply = Task { try await bar.apply() }
        for _ in 0 ..< 1_000 where !bar.assessment.isWaiting { await Task.yield() }
        bar.apps.append(ListedApp(6, "late", .accessory))
        await bar.change()
        bar.assessment.release()
        try await apply.value
        await bar.change()
        #expect(bar.assessment.allowed == ["shown", "regular", "late"])
        bar.hider.stop()
    }

    @Test("After an activation failed, the next change tries again, though nothing it asks about has changed")
    func failedActivationIsRetried() async throws {
        let bar = Bar()
        try await bar.apply()
        bar.assessment.refusals = 1
        await #expect(throws: RecordedAssessment.Refused.self) { try await bar.apply(hidden: ["hidden", "regular"]) }
        #expect(bar.assessment.allowed == ["shown", "regular"], "the old assertion is still up")
        await bar.change()
        #expect(bar.assessment.allowed == ["shown"])
        bar.hider.stop()
    }

    @Test("A change right after another is a try of its own, so it makes up for an activation that failed at the first")
    func eachChangeIsATry() async throws {
        let bar = Bar()
        try await bar.apply()
        bar.apps.append(ListedApp(6, "late", .accessory))
        bar.assessment.refusals = 1
        bar.post()
        // Two in the very same step share one try.
        await Task.yield()
        bar.post()
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(bar.assessment.allowed == ["shown", "regular", "late"])
        bar.hider.stop()
    }

    @Test("After a MenuBarAgent restart whose new assertion failed, the next change activates one, though the allowance is the same")
    func owedReinstall() async throws {
        let bar = Bar()
        try await bar.apply()
        bar.hider.noteAssertionUncertain()
        bar.assessment.refusals = 1
        await #expect(throws: RecordedAssessment.Refused.self) { try await bar.hider.reinstall() }
        #expect(!bar.hider.hasReliableAssertion)
        await bar.change()
        #expect(bar.assessment.activations == 2 && bar.hider.hasReliableAssertion)
        bar.hider.stop()
    }

    @Test("A change found without Accessibility, or during a Zen that is no longer allowed, drops the assertion", arguments: [false, true])
    func permissionIsCheckedAtEveryChange(zen: Bool) async throws {
        let bar = Bar()
        var zenAllowed = true
        bar.hider.temporaryZenAuthorized = { zenAllowed }
        try await bar.hider.apply(hidden: ["hidden"], hiddenSystemItems: [], alwaysAllowed: ["shown"], temporaryZen: zen)
        #expect(bar.assessment.isActive)
        if zen { zenAllowed = false } else { bar.trusted = false }
        await bar.change()
        #expect(!bar.assessment.isActive)
        // Stopped for good, until something is hidden again.
        bar.trusted = true
        zenAllowed = true
        await bar.change()
        #expect(!bar.assessment.isActive)
    }
}
