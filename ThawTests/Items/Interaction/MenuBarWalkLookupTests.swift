//
//  MenuBarWalkLookupTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import MenuBarModel
import Testing
@testable import Thaw

/// When an extras-bar lookup that failed is a timeout (walk closure item 8): cannotComplete after the call's whole
/// messaging timeout. A sooner failure is an empty answer.
extension MenuBarWalkConcurrencyTests {
    private static func failed(_ result: AXError, after milliseconds: Int) -> Provider.FailedLookup {
        Provider.FailedLookup(result: result, elapsed: .milliseconds(milliseconds))
    }

    /// A walk of app alone, whose read fails its lookup as lookup says.
    private static func walk(_ app: NSRunningApplication, failing lookup: Provider.FailedLookup) async -> Provider.InventorySnapshot {
        var reader = patientReader(apps: [app]) { _ in [] }
        reader.read = { _, _, _, _, _ in ([], true, lookup) }
        return await discovery(reader)
    }

    @Test("Only cannotComplete after the lookup's whole timeout, less the tolerance, is a timeout")
    func lookupTimeoutRule() {
        #expect(Provider.lookupMessagingTimeout == .milliseconds(250))
        #expect(Provider.lookupTimeoutTolerance == .milliseconds(25))
        #expect(!Provider.isTimeout(nil))
        for milliseconds in [0, 60, 200, 224] {
            #expect(!Provider.isTimeout(Self.failed(.cannotComplete, after: milliseconds)), "\(milliseconds) ms")
        }
        for milliseconds in [225, 250, 400] {
            #expect(Provider.isTimeout(Self.failed(.cannotComplete, after: milliseconds)), "\(milliseconds) ms")
        }
        #expect(!Provider.isTimeout(Self.failed(.noValue, after: 400)), "no extras bar, however slow, is an answer")
    }

    @Test("A read's verdict: its items unless it stopped short or its lookup timed out, and why it was late")
    func readVerdicts() {
        let items = [Self.item(for: 1)]
        #expect(WalkReadRun.verdict(for: (items, true, nil)) == .answered(items))
        #expect(WalkReadRun.verdict(for: ([], true, Self.failed(.cannotComplete, after: 200))) == .answered([]))
        #expect(WalkReadRun.verdict(for: ([], true, Self.failed(.cannotComplete, after: 300))) == .timedOut(.lookupTimedOut(elapsed: .milliseconds(300))))
        #expect(WalkReadRun.verdict(for: (items, false, nil)) == .timedOut(.budget))
        #expect(Provider.describe(.budget) == "its budget ran out")
        #expect(Provider.describe(.lookupTimedOut(elapsed: .milliseconds(251))) == "its extras-bar lookup failed with cannotComplete after 251 ms")
    }

    @Test(
        "A lookup that fails with cannotComplete before its timeout is an empty answer: no strike, and not a late owner",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 1, "needs an app besides the test host"),
        arguments: [60, 200]
    )
    func fastLookupFailureIsAnAnswer(milliseconds: Int) async throws {
        let app = try #require(Self.plainApps.first)
        let pid = app.processIdentifier

        let snapshot = await Self.walk(app, failing: Self.failed(.cannotComplete, after: milliseconds))

        #expect(Provider.slowResponders.withLock { $0.strikes(for: pid) } == 0)
        #expect(!Provider.lateOwners().contains(pid))
        #expect(snapshot.completed)
    }

    @Test(
        "A lookup that fails with cannotComplete at its timeout is late: struck, a late owner, and the outcome says why",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 1, "needs an app besides the test host"),
        arguments: [250, 400]
    )
    func timedOutLookupIsLate(milliseconds: Int) async throws {
        let app = try #require(Self.plainApps.first)
        let pid = app.processIdentifier
        let lookup = Self.failed(.cannotComplete, after: milliseconds)

        let snapshot = await Self.walk(app, failing: lookup)

        #expect(Provider.slowResponders.withLock { $0.strikes(for: pid) } == 1)
        #expect(Provider.lateOwners().contains(pid))
        #expect(!snapshot.completed)

        var reader = Self.patientReader(apps: [app]) { _ in [] }
        reader.read = { _, _, _, _, _ in ([], true, lookup) }
        let outcome = await Provider.walkJob(
            Provider.WalkApp(running: app, bundleID: "walk.lookup", ourBundleID: nil, formerHosts: []),
            reader: reader,
            mayUseReserved: false,
            until: Self.farOff
        )
        guard case let .timedOut(_, _, _, reason) = outcome else {
            Issue.record("expected a timeout, got \(outcome)")
            return
        }
        #expect(reason == .lookupTimedOut(elapsed: .milliseconds(milliseconds)))
    }
}
