//
//  BarReadGateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os
import Testing
@testable import Thaw

/// No layout is captured from a cache that can't stand for the bar (ONB-016, G1): without Accessibility, or before a
/// steady read. A profile save, an automatic backup and a swap refuse; an explicit update says why; the keeper holds
/// its save and makes it on the next steady read. A read that missed only a hung app whose items are known is steady,
/// so it still saves.
@MainActor
@Suite("Bar read gate", .serialized, .scratchDefaults)
struct BarReadGateTests {
    private static let untrusted = BarReadGate.Override(trusted: false, steady: true)
    /// Trusted, with steadiness read from the item manager's own record.
    private static let trustedByRecord = BarReadGate.Override(trusted: true, steady: nil)

    /// A read in which every owner known to have items answered.
    private static let completeRead = BarReadRecord.Read(hasFreshKnownInventory: true)
    /// A read that missed a hung app whose items the cache already holds: steady, not complete.
    private static let hungAppRead = BarReadRecord.Read(hasFreshKnownInventory: false, hasSteadyKnownInventory: true)
    /// A read that missed an app whose items aren't known: neither.
    private static let partialRead = BarReadRecord.Read(hasFreshKnownInventory: false, hasSteadyKnownInventory: false)

    private func capture(with manager: MenuBarItemManager) throws -> MenuBarLayoutSnapshot {
        let directory = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        return try ProfileManager(profilesDirectory: directory).captureCurrentLayout(from: manager, groups: .empty)
    }

    @Test("The readability: untrusted wins, then a steady read")
    func readability() {
        #expect(BarReadability.of(trusted: false, steady: true) == .untrusted)
        #expect(BarReadability.of(trusted: false, steady: false) == .untrusted)
        #expect(BarReadability.of(trusted: true, steady: false) == .notSteady)
        #expect(BarReadability.of(trusted: true, steady: true) == .readable)
    }

    @Test("Without Accessibility a capture throws, whatever the cache read")
    func untrustedRefuses() {
        let manager = MenuBarItemManager()
        manager.cacheCycleState.note(.init(read: Self.completeRead))
        BarReadGate.$override.withValue(Self.untrusted) {
            #expect(manager.barReadability == .untrusted)
            #expect(throws: ProfileCaptureError.barUnreadable(.untrusted)) { try capture(with: manager) }
        }
    }

    @Test("Before any read, and after a read that wasn't steady, a capture throws")
    func notSteadyRefuses() {
        let manager = MenuBarItemManager()
        BarReadGate.$override.withValue(Self.trustedByRecord) {
            #expect(throws: ProfileCaptureError.barUnreadable(.notSteady)) { try capture(with: manager) }
            manager.cacheCycleState.note(.init(read: Self.partialRead))
            #expect(manager.barReadability == .notSteady)
            #expect(throws: ProfileCaptureError.barUnreadable(.notSteady)) { try capture(with: manager) }
        }
    }

    @Test("A revocation and regain during a read leave it unsteady, so a save before the next read refuses (ONB-016)")
    func trustChangeDuringRead() {
        AccessibilityTrustGeneration.$forTesting.withValue(OSAllocatedUnfairLock(initialState: 0)) {
            BarReadGate.$override.withValue(Self.trustedByRecord) {
                let manager = MenuBarItemManager()
                manager.cacheCycleState.note(.init(read: Self.completeRead))
                #expect(manager.barReadability == .readable)
                var walk = BarReadRecord.Pass()
                AccessibilityTrustGeneration.bump()
                #expect(manager.barReadability == .notSteady, "the transition leaves the last read unable to stand for the bar")
                AccessibilityTrustGeneration.bump()
                // The walk saw the refusals as apps with no items, and ends trusted again: still not steady.
                walk.read = Self.completeRead
                manager.cacheCycleState.note(walk)
                #expect(!manager.cacheCycleState.lastRead.isSteady)
                #expect(throws: ProfileCaptureError.barUnreadable(.notSteady)) { try capture(with: manager) }
                // A read that began after the transitions stands for the bar again.
                manager.cacheCycleState.note(.init(read: Self.completeRead))
                #expect(manager.barReadability == .readable)
            }
        }
    }

    @Test("A read that ends without Accessibility isn't steady")
    func untrustedAtTheEnd() {
        let manager = MenuBarItemManager()
        BarReadGate.$override.withValue(Self.untrusted) {
            manager.cacheCycleState.note(.init(read: Self.completeRead))
        }
        #expect(!manager.cacheCycleState.lastRead.isSteady)
    }

    @Test("A read that missed only a hung app whose items are known still captures")
    func hungAppStillCaptures() throws {
        let manager = MenuBarItemManager()
        try BarReadGate.$override.withValue(Self.trustedByRecord) {
            manager.cacheCycleState.note(.init(read: Self.hungAppRead))
            #expect(!manager.cacheCycleState.lastRead.isComplete)
            #expect(manager.cacheCycleState.lastRead.isSteady)
            #expect(manager.barReadability == .readable)
            _ = try capture(with: manager)
        }
    }

    @Test("Explicit saves throw a readable error and write nothing")
    func explicitSavesThrow() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, _ in
            let appState = AppState()
            let id = try #require(manager.profiles.first?.id)
            let before = try manager.loadProfile(id: id)
            let count = manager.profiles.count
            try BarReadGate.$override.withValue(Self.untrusted) {
                for scope in [ProfileManager.ProfileUpdateScope.all, .layoutOnly] {
                    #expect(throws: ProfileCaptureError.barUnreadable(.untrusted)) {
                        try manager.updateProfile(id: id, scope: scope, appState: appState)
                    }
                }
                #expect(throws: ProfileCaptureError.self) { try manager.saveProfile(name: "New", from: appState) }
                #expect(throws: ProfileCaptureError.self) { try manager.saveMacOSDefaultsProfile(from: appState) }
                // A configuration-only update reads no layout, so it still saves.
                try manager.updateProfile(id: id, scope: .configurationOnly, appState: appState)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            #expect(try encoder.encode(manager.loadProfile(id: id).menuBarLayout) == encoder.encode(before.menuBarLayout), "the layout is unchanged")
            #expect(manager.profiles.count == count)
            let message = try #require(ProfileCaptureError.barUnreadable(.untrusted).errorDescription)
            #expect(message.contains("Accessibility"))
            #expect(ProfileCaptureError.barUnreadable(.notSteady).errorDescription?.contains("still reading") == true)
        }
    }

    @Test("The Profiles page's update, preview and current setup refuse with the same error")
    func profilesPageRefuses() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, _ in
            let appState = AppState()
            let id = try #require(manager.profiles.first?.id)
            let performer = ProfilePagePerformer(profileManager: manager, appState: appState)
            BarReadGate.$override.withValue(Self.untrusted) {
                #expect(throws: ProfileCaptureError.self) { try performer.perform(.update(id: id, scope: .layoutOnly)) }
                #expect(throws: ProfileCaptureError.self) { try performer.perform(.currentSetup) }
                #expect(throws: ProfileCaptureError.self) { try performer.diff(for: manager.loadProfile(id: id)) }
            }
        }
    }

    @Test("An automatic backup is skipped while the bar can't be read")
    func backupSkipped() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let appState = AppState()
        let requests = LayoutBackups.BackupRequests()
        let outcome = await LayoutBackups.$asked.withValue(requests) {
            await BarReadGate.$override.withValue(Self.untrusted) {
                await LayoutBackups.makeBeforeWaiting(.beforeRestore, appState: appState, in: folder)
            }
        }
        guard case .accessUnavailable(.barUnreadable(.untrusted)) = outcome else {
            Issue.record("A lost grant must be terminal, not an unreadable-bar retry")
            return
        }
        #expect(outcome.recoverableURL == nil && outcome.lease == nil)
        #expect(requests.reasons == [.beforeRestore], "the change still asked for one")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(throws: ProfileCaptureError.self) {
            try BarReadGate.$override.withValue(Self.untrusted) { try LayoutBackups.capture(.beforeReset, appState: appState) }
        }
    }

    @Test("The Swap bar has no layout to swap while the bar can't be read")
    func swapRefuses() {
        let appState = AppState()
        let env = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        BarReadGate.$override.withValue(Self.untrusted) {
            #expect(env.layout() == nil)
        }
        BarReadGate.$override.withValue(.init(trusted: true, steady: true)) {
            #expect(env.layout() != nil)
        }
    }

    @Test("A steady read tells the cache's hook; a read that isn't, or none, doesn't")
    func steadyReadHook() {
        let state = MenuBarItemManager.CacheCycleState()
        var told = 0
        state.onSteadyRead = { told += 1 }
        BarReadGate.$override.withValue(Self.trustedByRecord) {
            state.note(.init())
            state.note(.init(read: Self.partialRead))
            #expect(told == 0)
            state.note(.init(read: Self.hungAppRead))
            state.note(.init(read: Self.completeRead))
        }
        #expect(told == 2)
    }

    @Test("The keeper holds a save the bar couldn't be read for, and makes it on the next steady read")
    func keeperRetries() async throws {
        let id = UUID()
        let readable = FixtureState(false)
        var saves = [UUID]()
        let keeper = ProfileLayoutKeeper(delay: .zero, target: { id }, save: {
            guard readable.value else { throw ProfileCaptureError.barUnreadable(.untrusted) }
            saves.append($0)
        }, sleep: { _ in })
        keeper.noteUserLayoutChange()
        try await waitUntil { keeper.awaitingReadableBar == id }
        #expect(saves.isEmpty)
        // Still unreadable at the next steady read: held again, not dropped.
        keeper.barReadSteadily()
        #expect(keeper.awaitingReadableBar == id)
        readable.value = true
        keeper.barReadSteadily()
        #expect(saves == [id])
        #expect(keeper.awaitingReadableBar == nil)
        keeper.barReadSteadily()
        #expect(saves == [id], "one held save, made once")
    }

    @Test("A held save is dropped when another profile is active by the next steady read")
    func keeperDropsAfterSwitch() async throws {
        var active = UUID()
        let held = active
        var attempts = 0
        let keeper = ProfileLayoutKeeper(delay: .zero, target: { active }, save: { _ in
            attempts += 1
            throw ProfileCaptureError.barUnreadable(.notSteady)
        }, sleep: { _ in })
        keeper.noteUserLayoutChange()
        try await waitUntil { keeper.awaitingReadableBar == held }
        active = UUID()
        keeper.barReadSteadily()
        #expect(keeper.awaitingReadableBar == nil)
        #expect(attempts == 1, "the held save wasn't tried for another profile")
    }

    @Test("The app's keeper saves a held change once the cache notes a steady read")
    func appKeeperRetriesOnSteadyRead() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["Work"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = ProfileManager(profilesDirectory: directory)
        do {
            // An app state's, wired as after setup: the keeper reads the held-layout state through it (#474).
            let appState = AppState()
            let itemManager = appState.itemManager
            itemManager.appState = appState
            let id = try #require(profiles.profiles.first?.id)
            profiles.activeProfileID = id
            let before = try profiles.loadProfile(id: id).modifiedAt
            let keeper = ProfileLayoutKeeper(profileManager: profiles, itemManager: itemManager, groupManager: MenuBarItemGroupManager(scratch: .empty))
            try await BarReadGate.$override.withValue(Self.trustedByRecord) {
                keeper.noteUserLayoutChange()
                try await waitUntil(timeout: .seconds(10)) { keeper.awaitingReadableBar == id }
                #expect(try profiles.loadProfile(id: id).modifiedAt == before)
                itemManager.cacheCycleState.note(.init(read: Self.completeRead))
                try await waitUntil { keeper.awaitingReadableBar == nil }
                #expect(try profiles.loadProfile(id: id).modifiedAt != before)
            }
            withExtendedLifetime(appState) {}
        }
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !condition() {
            try #require(start.duration(to: .now) < timeout, "timed out")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
