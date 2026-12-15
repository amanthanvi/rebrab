//
//  TraitChecksTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// What WindowsOffDesktopTrait decides after a test, on stubbed inputs.
@Suite("The trait's after-test checks")
struct TraitChecksTests {
    private struct Failed: Error {}

    @Test("Only windows that became visible during the test are named; those visible at its start are the baseline")
    func scanUsesTheBaseline() {
        let visible = [
            WindowScan.Seen(number: 41, layer: 0, alpha: 1, bounds: .zero),
            WindowScan.Seen(number: 42, layer: 0, alpha: 1, bounds: .zero),
        ]
        var recorded: [String] = []
        WindowsOffDesktopTrait.scan(visible: { visible }, baseline: [41], record: { recorded.append($0) })
        #expect(recorded.count == 1 && recorded[0].contains("window 42"))
        recorded = []
        WindowsOffDesktopTrait.scan(visible: { visible }, baseline: [41, 42], record: { recorded.append($0) })
        #expect(recorded.isEmpty, "a run with the app's own windows up reports none of them")
    }

    @Test("The baseline is the numbers of the windows visible at the start")
    func baselineIsTheVisibleNumbers() {
        let visible = [WindowScan.Seen(number: 7, layer: 0, alpha: 1, bounds: .zero), WindowScan.Seen(number: 9, layer: 25, alpha: 1, bounds: .zero)]
        #expect(WindowsOffDesktopTrait.baseline(of: visible, isPreviewRun: false) == [7, 9], "a run without the flag has its own windows")
        #expect(WindowsOffDesktopTrait.baseline(of: visible, isPreviewRun: true).isEmpty, "a preview run reports every window left up")
        #expect(WindowsOffDesktopTrait.baseline(of: [], isPreviewRun: false).isEmpty)
    }

    @MainActor
    @Test("A report kept from outside a test becomes an issue of the next scope, once")
    func keptReportsBecomeIssues() {
        var older: [String] = []
        WindowTripwire.drainPending { older.append($0) }
        defer { for text in older { Issue.record(Comment(rawValue: text)) } }
        TripwireWitness.with({ $0.isTestCurrent = { false }; $0.isPreviewRun = { true } }) { WindowTripwire.report("a kept report") }
        #expect(WindowTripwire.pendingCount == 1)
        withKnownIssue("a kept report becomes an issue", { WindowsOffDesktopTrait.drainIntoIssues() }, matching: { issue in
            issue.comments.contains { $0.rawValue.contains("(from outside a test) a kept report") }
        })
        #expect(WindowTripwire.pendingCount == 0)
    }

    @Test("A key window after the test is named by class; none is not")
    func keyWindowDecision() {
        #expect(WindowsOffDesktopTrait.keyWindowIssue(className: nil) == nil)
        #expect(WindowsOffDesktopTrait.keyWindowIssue(className: "NSPanel")?.contains("NSPanel") == true)
    }

    @Test("A test that throws still has its checks run, and the error is rethrown")
    func checksRunWhenTheTestThrows() async {
        final class Ran: @unchecked Sendable { var checks = 0 }
        let ran = Ran()
        var caught = false
        do {
            try await WindowsOffDesktopTrait.run({ throw Failed() }, thenChecks: { ran.checks += 1 })
        } catch is Failed {
            caught = true
        } catch {}
        #expect(caught, "rethrown")
        #expect(ran.checks == 1, "checked")

        try? await WindowsOffDesktopTrait.run({}, thenChecks: { ran.checks += 1 })
        #expect(ran.checks == 2, "and checked when it passes")
    }

    @MainActor
    @Test("The trait runs every check after a test, through its hooks, and gives the keys back")
    func provideScopeRunsEveryCheck() async throws {
        final class Effects: @unchecked Sendable {
            var frontmostReads = 0
            var visibleReads = 0
            var deactivations = 0
            var orderedOut = 0
            /// What the tripwire had kept when the test's own body ran: the entry drain must have emptied it.
            var pendingInBody = -1
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        func run(frontmost: @escaping @Sendable (Int) -> pid_t?, keyClass: String?, seen: Int?) async throws -> (Effects, Set<String>) {
            let effects = Effects()
            var hooks = TripwireContext.hooks
            hooks.isPreviewRun = { true }
            hooks.frontmostPID = {
                defer { effects.frontmostReads += 1 }
                return frontmost(effects.frontmostReads)
            }
            hooks.deactivate = { effects.deactivations += 1 }
            hooks.keyWindowClassName = { keyClass }
            hooks.orderOutKeyWindow = { effects.orderedOut += 1 }
            hooks.visibleWindows = {
                defer { effects.visibleReads += 1 }
                // The same window at the start and at the end: in a preview run nothing is a baseline, so it is reported.
                guard let seen else { return [] }
                return [WindowScan.Seen(number: seen, layer: 0, alpha: 1, bounds: .zero)]
            }
            let texts = Texts()
            if effects.visibleReads == 0 {
                TripwireWitness.with({ $0.isTestCurrent = { false }; $0.isPreviewRun = { true } }) { WindowTripwire.report("a kept report") }
            }
            await withKnownIssue("the trait's checks", isIntermittent: false, {
                try? await TripwireContext.$hooks.withValue(hooks) {
                    try await WindowsOffDesktopTrait().provideScope(for: try #require(Test.current), testCase: nil) {
                        effects.pendingInBody = WindowTripwire.pendingCount
                    }
                }
            }, matching: { issue in
                let wanted = [
                    "(from outside a test) a kept report", "took the keys", "is the key window after the test", "has window 77",
                    "found at the start",
                ]
                for text in wanted where issue.comments.contains(where: { $0.rawValue.contains(text) }) {
                    texts.insert(text)
                    return true
                }
                return false
            })
            return (effects, texts.values)
        }

        var older: [String] = []
        WindowTripwire.drainPending { older.append($0) }
        defer { for text in older { Issue.record(Comment(rawValue: text)) } }
        let (effects, texts) = try await run(frontmost: { $0 == 0 ? 200 : ownPID }, keyClass: "NSPanel", seen: 77)
        #expect(texts == ["(from outside a test) a kept report", "took the keys", "is the key window after the test", "has window 77"], "\(texts)")
        #expect(effects.deactivations == 1, "the keys were given back")
        #expect(effects.orderedOut == 1, "and the key window was ordered out")
        #expect(effects.pendingInBody == 0, "the entry drain emptied what was kept before the test: \(effects.pendingInBody)")

        // Frontmost already at the start: the keys are given back before the test and after it. The host is not blamed for being
        // frontmost after (it was before), but a preview run says once that it was found so at the start.
        let (already, foundTexts) = try await run(frontmost: { _ in ownPID }, keyClass: nil, seen: nil)
        #expect(already.deactivations == 2, "yielded at entry and at exit: \(already.deactivations)")
        #expect(foundTexts == ["(from outside a test) a kept report", "found at the start"], "\(foundTexts)")
        #expect(already.pendingInBody == 0)
    }
}

private final class Texts: @unchecked Sendable {
    var values: Set<String> = []
    func insert(_ text: String) { values.insert(text) }
}
