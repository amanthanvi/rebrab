//
//  StandardAllowListHider.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarModel
import ThawModuleKit

/// Standard hiding through assessment mode: everything running is allowed
/// except the hidden apps, so apps that launch later are shown. Each change
/// activates a new assertion before invalidating the old one.
///
/// The assertion is up only while it hides something on the bar: a hidden app
/// that is running, or an Apple item. With neither, it is dropped, since it
/// would otherwise hide Focus, Live Activities and apps outside
/// /Applications for nothing. Launches and quits, seen through KVO, re-check. A Present keeps an
/// allow-everything assertion up instead of dropping it, so Apple items do not
/// flash back and away while one hidden app is shown.
@MainActor
final class StandardAllowListHider {
    static let diagLog = DiagLog(category: "StandardAllowListHider")
    private let assessment: any AssessmentControlling
    private let isTrusted: @MainActor () -> Bool
    var assertionChanged: (() -> Void)?

    init(
        assessment: any AssessmentControlling = AssessmentModeController(),
        runningApps: RunningAppList = .shared,
        isTrusted: (@MainActor () -> Bool)? = nil
    ) {
        self.assessment = assessment
        self.runningApps = runningApps
        if let isTrusted {
            self.isTrusted = isTrusted
        } else if assessment is AssessmentModeController {
            self.isTrusted = { LiveAccessibilityTrust.isTrusted() }
        } else {
            self.isTrusted = { LiveAccessibilityTrust.overrideForTesting?() ?? true }
        }
    }
    /// The running list this reads and follows; a test supplies its own.
    private let runningApps: RunningAppList
    private var hidden: Set<String> = []
    private var hiddenSystemItems: Set<AssessmentSystemItem> = []
    private var alwaysAllowed: Set<String> = []
    private var keepsAssertion = false
    private(set) var isTemporaryZen = false
    var temporaryZenAuthorized: (() -> Bool)?
    private var lastAllow: [String] = []
    private var lastSystemItems: [AssessmentSystemItem] = []
    private var observation: RunningAppList.Observation?
    /// Bumped by stop(): a reapply a launch queued earlier must not raise the assertion again.
    private var generation = 0
    /// An Apple item outside the nine is hidden: only an active assertion hides it (it hides all of them).
    private var needsAssertion = false
    /// MenuBarAgent restarts asked for so far, and how many an activation has answered: while they differ, an
    /// unchanged allowance is activated again (reinstall()). A restart noticed while an activation runs isn't
    /// answered by that one.
    private var reinstallsAsked = 0
    private var reinstallsAnswered = 0
    /// MenuBarAgent restarted and no activation has landed since: the new agent may not hold the assertion (#246).
    private var isAssertionUncertain = false
    /// The apps that can own menu bar items and that Rebrab has never seen:
    /// every running app but the background-only ones (activation policy
    /// .prohibited). Background processes starting and quitting leave the
    /// allow-list as it is, so no new assertion is installed. Apps Rebrab
    /// knows (its record and retained items) come in through alwaysAllowed,
    /// whatever their activation policy.
    ///
    /// The policy can change while an app runs, so it is asked for each time, which is a round trip to LaunchServices for
    /// each app. A hidden app is left out and an always allowed one let in whatever theirs are, so those aren't asked.
    lazy var runningBundleIDs: () -> Set<String> = { [weak self] in
        guard let self else { return [] }
        let decided = hidden.union(alwaysAllowed)
        return Self.menuBarCapableApps(knownOwners: [], among: runningApps.apps().filter { $0.bundleIdentifier.map(decided.contains) == false })
    }

    /// Every running app, whatever its activation policy: a hidden app stays
    /// hidden by the assertion even when it is background-only.
    lazy var allRunningBundleIDs: () -> Set<String> = { [runningApps] in Set(runningApps.apps().compactMap(\.bundleIdentifier)) }

    /// The bundle IDs of running apps that can show menu bar items, plus owners already known to.
    static func menuBarCapableApps(knownOwners: Set<String>, among apps: [RunningAppList.Entry] = RunningAppList.shared.apps()) -> Set<String> {
        let apps = apps.filter { $0.bundleIdentifier != nil && $0.app.activationPolicy != .prohibited }
        return Set(apps.compactMap(\.bundleIdentifier)).union(knownOwners)
    }

    /// The one reapply running; callers that arrive meanwhile wait for it, and it runs once more for them.
    private var running: Task<Void, Never>?
    private var runAgain = false
    private var lastError: (any Error)?

    var isActive: Bool {
        assessment.isActive
    }

    /// A retained assertion is insufficient during a MenuBarAgent restart.
    var hasReliableAssertion: Bool { assessment.isActive && !isAssertionUncertain }

    /// The hidden apps while the assertion leaves their app out. One that launches now registers its item while
    /// concealed, and such an item gets no Accessibility extras menu bar, so it can't re-pair while the assertion
    /// leaves its app out (#231). Empty while no assertion is up, and while a MenuBarAgent restart leaves it unsure
    /// whether the new agent holds one: a launch then settles as it always did.
    ///
    /// The assertion in force allows exactly lastAllow, so a hidden app outside it is concealed whether or not the last
    /// apply landed: a failed activation leaves both lastAllow and the old assertion as they were (#255, item 3).
    var concealedBundleIDs: Set<String> {
        guard !isAssertionUncertain else { return [] }
        return Self.concealed(hidden: hidden, installedAllow: Set(lastAllow), isActive: assessment.isActive)
    }

    /// MenuBarAgent restarted: until an activation lands, the assertion this side holds as active may be gone.
    func noteAssertionUncertain() {
        assertionChanged?()
        isAssertionUncertain = true
    }

    /// The restart's reinstall landed, or found nothing to install.
    func noteAssertionReinstalled() {
        assertionChanged?()
        isAssertionUncertain = false
    }

    /// concealedBundleIDs from the hider's state: the hidden apps the active assertion doesn't allow.
    nonisolated static func concealed(hidden: Set<String>, installedAllow: Set<String>, isActive: Bool) -> Set<String> {
        isActive ? hidden.subtracting(installedAllow) : []
    }

    /// - Parameter keepingAssertion: a Present is showing an app; keep an
    ///   assertion up even when nothing is left to hide.
    /// - Parameter needingAssertion: an Apple item outside the nine is in a
    ///   hidden section, which only an active assertion hides.
    func apply(
        hidden: Set<String>,
        hiddenSystemItems: Set<AssessmentSystemItem>,
        alwaysAllowed: Set<String>,
        keepingAssertion: Bool = false,
        needingAssertion: Bool = false,
        temporaryZen: Bool = false
    ) async throws {
        isTemporaryZen = temporaryZen
        self.hidden = hidden
        self.hiddenSystemItems = hiddenSystemItems
        self.alwaysAllowed = alwaysAllowed
        keepsAssertion = keepingAssertion
        needsAssertion = needingAssertion
        try await reapply()
    }

    /// Installs the current allowance again as a new assertion, even when it is unchanged. MenuBarAgent
    /// restarting (launchd, Tools › Restart Menu Bar…) can drop the assertion while this side still holds it
    /// as active, and an unchanged allowance would otherwise never be activated again. With nothing to hide
    /// nothing is installed.
    /// Returns whether an assertion is up afterwards; false when there was nothing to install.
    @discardableResult
    func reinstall() async throws -> Bool {
        guard !hidden.isEmpty || !hiddenSystemItems.isEmpty || keepsAssertion || needsAssertion else { return false }
        // Answered only by an activation that starts after this, so a reapply already running can't stand in for it.
        reinstallsAsked += 1
        try await reapply()
        return assessment.isActive
    }

    /// What the next assertion allows, or nil when none should be up.
    static func allowance(
        hidden: Set<String>,
        hiddenSystemItems: Set<AssessmentSystemItem>,
        alwaysAllowed: Set<String>,
        running: Set<String>,
        keepsAssertion: Bool,
        isActive: Bool,
        needsAssertion: Bool = false
    ) -> (apps: [String], systemItems: [AssessmentSystemItem])? {
        let hiddenRunning = hidden.intersection(running)
        guard !hiddenRunning.isEmpty || !hiddenSystemItems.isEmpty || needsAssertion || (keepsAssertion && isActive) else {
            return nil
        }
        let apps = running.subtracting(hiddenRunning).union(alwaysAllowed).sorted()
        return (apps, AssessmentSystemItem.allCases.filter { !hiddenSystemItems.contains($0) })
    }

    /// Applies the current state, one activation at a time. Returns only once
    /// an activation reflecting it has landed (or failed), so a caller about
    /// to press a revealed item finds its app allowed; a superseded activation
    /// is not mistaken for the current one.
    private func reapply() async throws {
        runAgain = true
        if let running {
            await running.value
        } else {
            let task = ExplicitLayoutEdit.automaticTask { [weak self] in
                while let self, runAgain {
                    runAgain = false
                    do {
                        try await reapplyOnce()
                        lastError = nil
                    } catch {
                        lastError = error
                    }
                }
                // In the same turn as the loop's last check: a caller arriving after it starts a new run
                // instead of waiting on this finished one.
                self?.running = nil
            }
            running = task
            await task.value
        }
        if let lastError { throw lastError }
    }

    private func reapplyOnce() async throws {
        guard isTrusted(), !isTemporaryZen || temporaryZenAuthorized?() == true else {
            stop()
            return
        }
        guard !hidden.isEmpty || !hiddenSystemItems.isEmpty || keepsAssertion || needsAssertion else {
            stop()
            return
        }
        observeRunningApplications()
        let (capable, allRunning) = runningApps.withOneReading { (runningBundleIDs(), allRunningBundleIDs()) }
        guard let next = Self.allowance(
            hidden: hidden,
            hiddenSystemItems: hiddenSystemItems,
            alwaysAllowed: alwaysAllowed,
            // A hidden app that is running stays hidden whatever its activation policy.
            running: capable.union(hidden.intersection(allRunning)),
            keepsAssertion: keepsAssertion,
            isActive: assessment.isActive,
            needsAssertion: needsAssertion
        ) else {
            // Nothing hidden is running: no assertion, but keep watching for one to launch.
            dropAssertion()
            return
        }
        let reinstalls = reinstallsAsked
        if assessment.isActive, next.apps == lastAllow, next.systemItems == lastSystemItems, reinstallsAnswered == reinstalls { return }
        let record = AllowanceRecord(
            apps: Set(next.apps), hidden: hidden, running: capable, allRunning: allRunning, alwaysAllowed: alwaysAllowed
        )
        Self.lastAllowance = record
        Self.logAllowance(record, systemItems: next.systemItems.count)
        let runGeneration = generation
        let trustGeneration = AccessibilityTrustGeneration.current
        do {
            try await assessment.activate(allowedBundleIDs: next.apps, systemItems: next.systemItems)
            // Suppress stale completion publication if Accessibility was revoked or stopped across the await.
            guard runGeneration == generation, isTrusted(), AccessibilityTrustGeneration.current == trustGeneration,
                  !isTemporaryZen || temporaryZenAuthorized?() == true else {
                dropAssertion()
                return
            }
            assertionChanged?()
            lastAllow = next.apps
            lastSystemItems = next.systemItems
            reinstallsAnswered = reinstalls
            isAssertionUncertain = false
        } catch AssessmentError.superseded {
            // Only stop() supersedes an activation now (reapplies run one at a time); nothing to install.
        }
    }

    /// A launch can need the assertion (a hidden app) or a wider allow-list; a quit can end the need.
    /// Observed through the running list: launch and quit notifications skip LSUIElement apps, most menu bar apps.
    private func observeRunningApplications() {
        guard observation == nil else { return }
        observation = runningApps.observe { [weak self] in
            guard let self else { return }
            let generation = self.generation
            Task { @MainActor in
                guard generation == self.generation else { return }
                try? await self.reapply()
            }
        }
    }

    private func dropAssertion() {
        Self.lastAllowance = nil
        assertionChanged?()
        assessment.invalidate()
        lastAllow = []
        lastSystemItems = []
    }

    /// Drops the assertion and forgets what it hid, so nothing queued before can raise it again.
    func stop() {
        generation += 1
        isTemporaryZen = false
        observation?.stop()
        observation = nil
        hidden = []
        hiddenSystemItems = []
        keepsAssertion = false
        needsAssertion = false
        reinstallsAnswered = reinstallsAsked
        isAssertionUncertain = false
        dropAssertion()
    }
}

/// The assessment-mode assertion the Standard hider drives: MenuBarClientCore's
/// in the app, a recording double in tests.
@MainActor
protocol AssessmentControlling: AnyObject {
    var isActive: Bool { get }
    func activate(allowedBundleIDs: [String], systemItems: [AssessmentSystemItem], timeout: TimeInterval) async throws
    func invalidate()
}

extension AssessmentControlling {
    func activate(allowedBundleIDs: [String], systemItems: [AssessmentSystemItem]) async throws {
        try await activate(allowedBundleIDs: allowedBundleIDs, systemItems: systemItems, timeout: 3)
    }
}

extension AssessmentModeController: AssessmentControlling {}
