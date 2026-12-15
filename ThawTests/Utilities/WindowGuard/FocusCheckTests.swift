//
//  FocusCheckTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The focus decision on stubbed inputs. Nothing here activates the host.
@Suite("A test that leaves the host frontmost is named, and the keys are given back")
struct FocusCheckTests {
    private final class Effects: @unchecked Sendable {
        var recorded: [String] = []
        var yields = 0
    }

    private func apply(before: pid_t?, after: pid_t?, strict: Bool = false) -> (verdict: FocusCheck.Verdict, effects: Effects) {
        let effects = Effects()
        let verdict = FocusCheck.apply(
            frontmostBefore: before, frontmostAfter: after, ownPID: 100, strict: strict,
            record: { effects.recorded.append($0) }, yieldKeys: { effects.yields += 1 }
        )
        return (verdict, effects)
    }

    @Test("Not frontmost before and frontmost after: an issue, and the keys are given back")
    func hostBecomesFrontmost() {
        let (verdict, effects) = apply(before: 200, after: 100)
        #expect(verdict == FocusCheck.Verdict(isIssue: true, yields: true))
        #expect(effects.recorded.count == 1, "the issue is recorded")
        #expect(effects.yields == 1, "and the keys are yielded once")
    }

    @Test("Not frontmost before or after: passes, with nothing recorded and no yield")
    func hostStaysBackground() {
        let (verdict, effects) = apply(before: 200, after: 200)
        #expect(verdict == FocusCheck.Verdict(isIssue: false, yields: false))
        #expect(effects.recorded.isEmpty)
        #expect(effects.yields == 0)
        #expect(apply(before: nil, after: nil).verdict.isIssue == false, "no frontmost app at all is not the host's fault")
    }

    @Test("Frontmost before and after: not the test's doing, unless the check is strict, but the keys are still given back")
    func hostWasAlreadyFrontmost() {
        let relative = apply(before: 100, after: 100)
        #expect(relative.verdict == FocusCheck.Verdict(isIssue: false, yields: true))
        #expect(relative.effects.recorded.isEmpty, "no issue: an earlier test or the person put it there")
        #expect(relative.effects.yields == 1, "yet no later test inherits the keys")

        let strict = apply(before: 100, after: 100, strict: true)
        #expect(strict.verdict == FocusCheck.Verdict(isIssue: true, yields: true), "strict: the host is never frontmost")
        #expect(strict.effects.recorded.count == 1)
        #expect(strict.effects.yields == 1)
    }

    @Test("The keys are given back before a test when the host is frontmost already, and not otherwise")
    func yieldsAtEntry() {
        #expect(FocusCheck.yieldsAtEntry(frontmost: 100, ownPID: 100))
        #expect(!FocusCheck.yieldsAtEntry(frontmost: 200, ownPID: 100))
        #expect(!FocusCheck.yieldsAtEntry(frontmost: nil, ownPID: 100))
    }

    @Test("A preview run says once that the host was found frontmost at the start; a run without the flag, and a host in the back, say nothing")
    func entryIssueDecision() {
        let found = FocusCheck.entryIssue(frontmost: 100, ownPID: 100, isPreviewRun: true)
        #expect(found?.contains("found at the start") == true)
        #expect(found?.contains("not this test") == true, "and that it isn't the test's doing")
        #expect(FocusCheck.entryIssue(frontmost: 100, ownPID: 100, isPreviewRun: false) == nil)
        #expect(FocusCheck.entryIssue(frontmost: 200, ownPID: 100, isPreviewRun: true) == nil)
        #expect(FocusCheck.entryIssue(frontmost: nil, ownPID: 100, isPreviewRun: true) == nil)
    }

    @Test("An app that says it is active is frontmost, whatever the workspace reports")
    func activeAppIsFrontmost() {
        #expect(FocusCheck.effectivePID(workspace: 200, isActive: true, ownPID: 100) == 100)
        #expect(FocusCheck.effectivePID(workspace: 200, isActive: false, ownPID: 100) == 200)
        #expect(FocusCheck.effectivePID(workspace: nil, isActive: false, ownPID: 100) == nil)
    }

    @Test("Frontmost before and not after is fine")
    func hostLeavesTheFront() {
        #expect(apply(before: 100, after: 200).verdict.isIssue == false)
    }

    @Test("The frontmost app is the host when its PID is this process's own")
    func frontmostPIDIsComparedWithOwn() {
        #expect(FocusCheck.isHostFrontmost(getpid(), ownPID: getpid()))
        #expect(FocusCheck.isHostFrontmost(getpid()), "by default against this process")
        #expect(!FocusCheck.isHostFrontmost(getpid() &+ 1))
        #expect(!FocusCheck.isHostFrontmost(nil))
    }

    @Test("The window scan names each window the server lists as seen, by number and layer, and nothing else")
    func scanRecordsEachSeenWindow() {
        var recorded: [String] = []
        let seen = [
            WindowScan.Seen(number: 41, layer: 0, alpha: 1, bounds: CGRect(x: 1, y: 2, width: 3, height: 4)),
            WindowScan.Seen(number: 42, layer: 25, alpha: 0.5, bounds: CGRect(x: 5, y: 6, width: 7, height: 8)),
        ]
        WindowsOffDesktopTrait.scan(visible: { seen }, baseline: [], record: { recorded.append($0) })
        #expect(recorded.count == 2)
        #expect(recorded.allSatisfy { $0.contains("window 4") && !$0.contains("bounds") })
        WindowsOffDesktopTrait.scan(visible: { [] }, record: { recorded.append($0) })
        #expect(recorded.count == 2, "no window, no issue")
    }
}
