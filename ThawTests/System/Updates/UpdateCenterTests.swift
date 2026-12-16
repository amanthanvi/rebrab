//
//  UpdateCenterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Software update consent and state")
struct UpdateCenterTests {
    @MainActor
    private final class Power: UpdatePowerSource {
        var onBattery = true
        var changed: (@MainActor () -> Void)?

        func start(onChange: @escaping @MainActor () -> Void) { changed = onChange }
        func stop() { changed = nil }
    }

    private func scratch() throws -> (UserDefaults, String) {
        let name = ScratchDefaults.name("UpdateCenterTests")
        return try (#require(UserDefaults(suiteName: name)), name)
    }

    @Test("No implicit check, including after old update keys or an invalid channel")
    func manualOnly() async throws {
        let (store, name) = try scratch()
        defer { ScratchDefaults.remove(name) }
        store.set(true, forKey: "SUEnableAutomaticChecks")
        store.set("development", forKey: "RebrabUpdateChannel")
        let center = UpdateCenter(store: store, installed: "1.1.0") { installed, channel in
            #expect(installed == "1.1.0")
            #expect(channel == .stableOnly)
            return try UpdateFixture.latest([UpdateFixture.release("1.2.0")])
        }
        center.start()
        defer { center.stop() }
        #expect(center.channel == .stableOnly)
        #expect(center.operation == nil)
        #expect(center.state == .idle)
        #expect(center.lastCheck == nil)
        #expect(center.check(automatic: true) == nil)
        let manual = try #require(center.check())
        #expect(center.check() == nil)
        #expect(center.state == .checking)
        await manual.value
        #expect(center.availableVersion == "1.2.0")
        #expect(center.lastCheck != nil)
        #expect(!store.rebrabUpdateChecks)
        #expect(UpdateCenter.available(in: store, installed: "1.2.0") == nil)
        center.select(.includingPreviews)
        #expect(store.rebrabUpdateChannel == "preview")
        #expect(center.state == .idle)
        #expect(center.availableVersion == nil)
        #expect(center.lastCheck == nil)
    }

    @Test("An opted-in check starts only in the scheduler process, then waits until due")
    func automatic() async throws {
        let (store, name) = try scratch()
        defer { ScratchDefaults.remove(name) }
        store.set(true, forKey: "RebrabUpdateChecks")
        store.set("2.0.0", forKey: "RebrabAvailableUpdate")
        let center = UpdateCenter(store: store, installed: "1.1.0") { _, _ in nil }
        center.watch()
        #expect(center.operation == nil)
        #expect(center.check(automatic: true) == nil)
        center.start()
        defer { center.stop() }
        let task = try #require(center.operation)
        await task.value
        #expect(center.state == .current)
        #expect(center.availableVersion == nil)
        center.start()
        #expect(center.operation == nil)
        #expect(store.rebrabUpdateChecks)
        UpdateCenter.reset(in: store)
        #expect(!store.rebrabUpdateChecks)
        #expect(store.object(forKey: "RebrabLastUpdateCheck") == nil)
    }

    @Test("Issue reporting offers a voluntary check without starting one, including after a failed check")
    func reporting() async throws {
        let (store, name) = try scratch()
        defer { ScratchDefaults.remove(name) }
        let center = UpdateCenter(store: store, installed: "1.2.0") { _, _ in nil }
        defer { center.stop() }
        func prompt(_ now: Date = .now) -> UpdateCenter.ReportPrompt? {
            UpdateCenter.reportPrompt(in: store, installed: center.installed, now: now)
        }
        #expect(prompt() == .offerCheck)
        #expect(center.operation == nil)
        #expect(!store.rebrabUpdateChecks)
        let failing = UpdateCenter(store: store, installed: "1.2.0") { _, _ in throw UpdateFailure.metadata }
        defer { failing.stop() }
        await failing.check()?.value
        #expect(failing.lastCheck != nil)
        #expect(prompt() == .offerCheck)
        await center.check()?.value
        #expect(prompt() == nil)
        #expect(prompt(Date.now.addingTimeInterval(6 * 3600)) == .offerCheck)
        #expect(prompt(Date.now.addingTimeInterval(-3600)) == .offerCheck)
        #expect(UpdateCenter.reportPrompt(in: store, installed: "1.3.0") == .offerCheck)
        store.set("1.3.0", forKey: UpdateCenter.availableKey)
        #expect(prompt() == .available("1.3.0"))
        center.select(.includingPreviews)
        #expect(prompt() == .offerCheck)
        await center.check()?.value
        #expect(prompt() == nil)
        UpdateCenter.reset(in: store)
        #expect(prompt() == .offerCheck)
        #expect(!store.rebrabUpdateChecks)
    }

    @Test("Checks slow down on battery, and a future clock cannot permanently suspend them")
    func cadence() {
        let now = Date()
        let earlier = now.addingTimeInterval(-86401)
        #expect(UpdateCenter.delay(since: earlier, now: now, battery: false) == 0)
        #expect(UpdateCenter.delay(since: earlier, now: now, battery: true) == 86399)
        #expect(UpdateCenter.delay(since: now.addingTimeInterval(1), now: now, battery: true) == 0)
        #expect(UpdateCenter.delay(since: nil, now: now, battery: false) == 0)
    }

    @Test("Power changes rearm opted-in checks immediately and only the scheduler watches power")
    func batteryScheduling() async throws {
        let (store, name) = try scratch()
        defer { ScratchDefaults.remove(name) }
        let power = Power()
        store.set(Date.now.addingTimeInterval(-25 * 3600), forKey: UpdateCenter.lastCheckKey)
        let center = UpdateCenter(store: store, installed: "1.1.0", power: power) { _, _ in nil }
        defer { center.stop() }
        center.start()
        #expect(power.changed == nil)
        #expect(center.operation == nil)
        center.stop()
        store.set(true, forKey: UpdateCenter.automaticKey)
        center.start()
        #expect(power.changed != nil)
        #expect(center.operation == nil)
        power.onBattery = false
        power.changed?()
        let task = try #require(center.operation)
        await task.value
        #expect(center.state == .current)
        power.onBattery = true
        power.changed?()
        #expect(center.operation == nil)
        center.stop()
        #expect(power.changed == nil)
    }

    @Test("Turning off the battery delay enables daily checks even on battery and reset removes the choice")
    func dailyOnBattery() async throws {
        let (store, name) = try scratch()
        defer { ScratchDefaults.remove(name) }
        let power = Power()
        store.set(true, forKey: UpdateCenter.automaticKey)
        store.set(Date.now.addingTimeInterval(-25 * 3600), forKey: UpdateCenter.lastCheckKey)
        let center = UpdateCenter(store: store, installed: "1.1.0", power: power) { _, _ in nil }
        defer { center.stop() }
        center.watch()
        #expect(power.changed == nil)
        center.start()
        #expect(center.operation == nil)
        let other = try #require(UserDefaults(suiteName: name))
        other.set(false, forKey: UpdateCenter.batteryKey)
        #expect(try await eventually { center.state == .current })
        #expect(power.changed == nil)
        UpdateCenter.reset(in: store)
        #expect(store.object(forKey: UpdateCenter.batteryKey) == nil)
        #expect(store.rebrabReduceUpdateChecksOnBattery)
        #expect(!store.rebrabUpdateChecks)
    }

    @Test("An obsolete request cannot replace a newer state, even when the transport ignores cancellation")
    func staleResult() async throws {
        let (store, name) = try scratch()
        defer { ScratchDefaults.remove(name) }
        let start = AsyncStream<Void>.makeStream()
        let end = AsyncStream<Void>.makeStream()
        defer { end.continuation.finish() }
        let center = UpdateCenter(store: store, installed: "1.1.0") { _, channel in
            guard channel == .stableOnly else { return nil }
            start.continuation.finish()
            await Task.detached { for await _ in end.stream {} }.value
            return try UpdateFixture.latest([UpdateFixture.release("2.0.0")])
        }
        defer { center.stop() }
        let old = try #require(center.check())
        for await _ in start.stream {}
        center.select(.includingPreviews)
        let current = try #require(center.check())
        await current.value
        let cleanup = try #require(center.stop(), "The old metadata request still owns its network session")
        end.continuation.finish()
        await cleanup.value
        #expect(old.isCancelled)
        #expect(center.state == .current)
        #expect(center.availableVersion == nil)
        let reply = center.terminationReply { Issue.record("An idle updater replied asynchronously") }
        #expect(reply == .terminateNow)
    }

    @Test("Revoking consent in another process stops a pending check and never publishes its result")
    func revoked() async throws {
        let (store, name) = try scratch()
        defer { ScratchDefaults.remove(name) }
        let other = try #require(UserDefaults(suiteName: name))
        store.set(true, forKey: UpdateCenter.automaticKey)
        let center = UpdateCenter(store: store, installed: "1.1.0") { _, _ in
            try await Task.sleep(for: .seconds(5))
            return try UpdateFixture.latest([UpdateFixture.release("2.0.0")])
        }
        center.start()
        defer { center.stop() }
        let task = try #require(center.operation)
        await Task.yield()
        other.set(false, forKey: UpdateCenter.automaticKey)
        await task.value
        #expect(task.isCancelled)
        #expect(center.state == .idle)
        #expect(center.availableVersion == nil)
    }

    @Test("A failed check is distinct from being up to date")
    func error() async throws {
        let (store, name) = try scratch()
        defer { ScratchDefaults.remove(name) }
        let center = UpdateCenter(store: store, installed: "1.1.0") { _, _ in throw URLError(.notConnectedToInternet) }
        await center.check()?.value
        #expect(center.state == .failed(.metadata))
        #expect(center.operation == nil)
        let task = try #require(center.check())
        center.cancel()
        await task.value
        #expect(task.isCancelled)
        #expect(center.state == .idle)
        center.stop()
    }
}
