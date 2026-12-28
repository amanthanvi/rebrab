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

    private func apply(before: pid_t?, after: pid_t?, strict: Bool = false) -> Effects {
        let effects = Effects()
        FocusCheck.apply(
            frontmostBefore: before, frontmostAfter: after, ownPID: 100, strict: strict,
            record: { effects.recorded.append($0) }, yieldKeys: { effects.yields += 1 }
        )
        return effects
    }

    @Test("Not frontmost before and frontmost after: an issue, and the keys are given back")
    func hostBecomesFrontmost() {
        let effects = apply(before: 200, after: 100)
        #expect(effects.recorded.count == 1, "the issue is recorded")
        #expect(effects.yields == 1, "and the keys are yielded once")
    }

    @Test("Not frontmost before or after: passes, with nothing recorded and no yield")
    func hostStaysBackground() {
        let effects = apply(before: 200, after: 200)
        #expect(effects.recorded.isEmpty)
        #expect(effects.yields == 0)
        #expect(apply(before: nil, after: nil).recorded.isEmpty, "no frontmost app at all is not the host's fault")
    }

    @Test("Frontmost before and after: not the test's doing, unless the check is strict, but the keys are still given back")
    func hostWasAlreadyFrontmost() {
        let relative = apply(before: 100, after: 100)
        #expect(relative.recorded.isEmpty, "no issue: an earlier test or the person put it there")
        #expect(relative.yields == 1, "yet no later test inherits the keys")

        let strict = apply(before: 100, after: 100, strict: true)
        #expect(strict.recorded.count == 1, "strict: the host is never frontmost")
        #expect(strict.yields == 1)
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
        #expect(apply(before: 100, after: 200).recorded.isEmpty)
    }
}
