//
//  ReplayOrderingRig.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@_spi(Testing) import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
final class ReplayOrderingRig {
    let bundleA = "com.example.a"
    let bundleB = "com.example.b"
    let directory: URL
    let suite = ScratchDefaults.name("replay-ordering")
    let defaults: UserDefaults
    let base: InMemoryPreferences
    let assessment = ReplayAssessment()
    let trust = RegainTrustBox(true)
    private let allowStandard: Bool
    private let fixtures = AccessibilityRegainAndWatchTests()

    var itemA: String { makeItem(for: bundleA).uniqueIdentifier }
    var itemB: String { makeItem(for: bundleB).uniqueIdentifier }

    init(mode: HidingBackendMode, allowStandard: Bool = false) throws {
        self.allowStandard = allowStandard
        let defaults = try #require(UserDefaults(suiteName: suite))
        self.defaults = defaults
        let directory = FileManager.default.temporaryDirectory.appending(path: "replay-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        defaults.set(mode.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let initial = TrackedApplications(pairs: [
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]), value: .dictionary(["isAllowed": .bool(true)])),
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.b")])]), value: .dictionary(["isAllowed": .bool(true)])),
        ])
        base = InMemoryPreferences([
            AccessibilityRegainAndWatchTests.trackedContainer: [TrackedApplications.preferenceKey: try initial.plist()],
        ])
        let control = fixtures.makeController(directory: directory, preferences: base)
        _ = try control.allowance.setAllowed(false, bundleID: bundleA)
    }

    func makeMechanism(
        preferences: (any PreferenceStore)? = nil, reactivate: (@Sendable (GrantTarget) -> GrantState)? = nil
    ) -> MenuBarMechanism {
        var control = fixtures.makeController(directory: directory, preferences: preferences ?? base, requiresGrants: reactivate != nil)
        if let reactivate {
            control = control.withGrantSimulation(activate: { _ in .bookmark(refreshed: false) }, reactivate: reactivate)
        }
        let standard = StandardAllowListHider(assessment: assessment, isTrusted: trust.get)
        let running = Set([bundleA, bundleB])
        standard.runningBundleIDs = { running }
        standard.allRunningBundleIDs = standard.runningBundleIDs
        return MenuBarMechanism(
            testing: control, modeDefaults: defaults, standard: standard, isAccessibilityTrusted: trust.get, isHidingAllowed: allowStandard
        )
    }

    func makeSectionController(_ mechanism: MenuBarMechanism, context: (any SectionControlContext)? = nil) -> RebrabSectionController {
        RebrabSectionController(context: context, hider: mechanism, defaults: defaults, ownBundleIDs: [])
    }

    func makeItem(for bundleID: String) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundleID), title: "Item", instanceIndex: 0),
            windowID: 5101, ownerPID: 201, sourcePID: 201, bounds: CGRect(x: 1000, y: 0, width: 24, height: 24),
            title: "Item", isOnScreen: true
        )
    }

    /// The tracked list with exactly these apps (bundle ID and switch).
    func setList(_ apps: [String: Bool]) throws {
        let pairs = apps.sorted { $0.key < $1.key }.map { trackedPair($0.key, allowed: $0.value) }
        try base.write(TrackedApplications(pairs: pairs).plist(), forKey: TrackedApplications.preferenceKey, in: AccessibilityRegainAndWatchTests.trackedContainer)
    }

    func switchValue(_ bundleID: String) throws -> Bool? {
        let key = TrackedApplications.preferenceKey
        let container = AccessibilityRegainAndWatchTests.trackedContainer
        return try TrackedApplications(plist: base.read(key, in: container)).isAllowed(bundleID: bundleID)
    }

    func setSwitch(_ value: Bool, for bundleID: String) throws {
        let key = TrackedApplications.preferenceKey
        let container = AccessibilityRegainAndWatchTests.trackedContainer
        var tracked = try TrackedApplications(plist: base.read(key, in: container))
        try tracked.setAllowed(value, bundleID: bundleID)
        try base.write(tracked.plist(), forKey: key, in: container)
    }

    func cleanUp() {
        ScratchDefaults.remove(suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The live adapter's refusals: its access check refuses before anything is set, and once access is gone every
/// read is refused too, until access returns. A refusal can also come from the write call itself, after the access
/// check passed, which the store can't place before or after the setter.
final class AccessGatedPreferences: PreferenceStore, @unchecked Sendable {
    enum Refusal: Sendable {
        case accessCheck
        case writeCall
    }

    private let base: InMemoryPreferences
    private let bundleID: String
    private let lock = NSLock()
    private var refusal: Refusal?
    private var readsRefused = false
    private var refusalsLeft = Int.max
    private var accessChecks = 0
    private var historyStorage: [Bool] = []
    /// Called when a refusal happens, before it's thrown.
    var onRefusal: (@Sendable () -> Void)?

    init(base: InMemoryPreferences, bundleID: String) {
        self.base = base
        self.bundleID = bundleID
    }

    /// Refuses writes at `point`, `times` times; with `blockingReads`, the first refusal also refuses every read
    /// until `restoreAccess`.
    func refuse(at point: Refusal, times: Int = .max, blockingReads: Bool) {
        lock.withLock {
            refusal = point
            refusalsLeft = times
            readsBlockOnRefusal = blockingReads
        }
    }

    private var readsBlockOnRefusal = false

    func restoreAccess() {
        lock.withLock {
            refusal = nil
            readsRefused = false
        }
    }

    var history: [Bool] { lock.withLock { historyStorage } }
    var accessCheckCount: Int { lock.withLock { accessChecks } }

    private func refusesHere(_ point: Refusal) -> Bool {
        lock.withLock {
            guard refusal == point, refusalsLeft > 0 else { return false }
            refusalsLeft -= 1
            if readsBlockOnRefusal { readsRefused = true }
            if refusalsLeft == 0 { refusal = nil }
            return true
        }
    }

    private func deny() throws -> Never {
        onRefusal?()
        throw PreferenceError.accessDenied(path: "/nonexistent/access-gated-fixture")
    }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        if lock.withLock({ readsRefused }) { try deny() }
        return try base.read(key, in: container)
    }

    func requireWriteAccess(in container: PreferenceContainer) throws {
        lock.withLock { accessChecks += 1 }
        if refusesHere(.accessCheck) { try deny() }
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        if refusesHere(.writeCall) { try deny() }
        try base.write(value, forKey: key, in: container)
        if let allowed = try TrackedApplications(plist: value).isAllowed(bundleID: bundleID) {
            lock.withLock { historyStorage.append(allowed) }
        }
    }
}
