//
//  NativeMoveAdmissionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Native reorder admission during a click")
struct NativeMoveAdmissionTests {
    @MainActor
    private final class Fixture: SettledEdit.Store {
        let start = ContinuousClock.now
        var elapsed = Duration.zero
        var heldUntil = Duration.zero
        var cancelWait = false
        var retry = false
        var ended = 0
        var walks = 0
        var writes = [Duration]()

        var admission: NativeMoveAdmission {
            NativeMoveAdmission(
                clickInProgress: { self.elapsed < self.heldUntil },
                now: { self.start + self.elapsed },
                sleep: { duration in
                    if self.cancelWait { throw CancellationError() }
                    self.elapsed += duration
                }
            )
        }

        func needsFreshWalk(for _: [MenuBarItem]) -> Bool { false }
        func takeSettleDeadline() -> ContinuousClock.Instant? { retry ? .now : nil }
        func endRetry() { ended += 1 }

        func run() async -> [String] {
            let item = MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("test"), title: "Sample", instanceIndex: 0),
                windowID: 42,
                ownerPID: 42,
                sourcePID: 42,
                bounds: CGRect(x: 120, y: 0, width: 24, height: 24),
                title: "Sample",
                isOnScreen: true
            )
            return await SettledEdit.run(
                paired: [item],
                liveItems: [item],
                store: self,
                admission: admission,
                walk: {
                    self.walks += 1
                    if self.walks == 1 { self.heldUntil = self.elapsed + .milliseconds(40) }
                    return [item]
                },
                failed: [],
                merge: +,
                edit: { _, walked in
                    self.writes.append(self.elapsed)
                    return walked ? ["retry"] : ["initial"]
                }
            )
        }
    }

    @Test("Plain left and right clicks protect only the affected item")
    func plainClicks() {
        for buttons in [1, 2] {
            #expect(NativeMoveAdmission.overlaps(["target"], buttons: buttons, modifiers: []) { "target" })
            #expect(!NativeMoveAdmission.overlaps(["target"], buttons: buttons, modifiers: []) { "other" })
            #expect(!NativeMoveAdmission.overlaps(["target"], buttons: buttons, modifiers: []) { nil })
        }
    }

    @Test("No button, modified gestures and chords do not even ask which item is under the pointer")
    func bypass() {
        var reads = 0
        func hit() -> String? {
            reads += 1
            return "target"
        }
        for flags: NSEvent.ModifierFlags in [.shift, .option, .control, .command, .function] {
            #expect(!NativeMoveAdmission.overlaps(["target"], buttons: 1, modifiers: flags, hit: hit))
        }
        for buttons in [0, 3, 4, 5] {
            #expect(!NativeMoveAdmission.overlaps(["target"], buttons: buttons, modifiers: [], hit: hit))
        }
        #expect(reads == 0)
    }

    @Test("An idle edit writes immediately and needs no fresh walk")
    func idle() async {
        let fixture = Fixture()
        #expect(await fixture.run() == ["initial"])
        #expect(fixture.writes == [.zero])
        #expect(fixture.walks == 0)
    }

    @Test("The first write and a click that starts during a retry walk both wait for release")
    func releaseAndRetry() async {
        let fixture = Fixture()
        fixture.heldUntil = .milliseconds(60)
        fixture.retry = true
        #expect(await fixture.run() == ["initial", "retry"])
        #expect(fixture.writes == [.milliseconds(60), .milliseconds(100)])
        #expect(fixture.walks == 2, "a wait invalidates the first retry walk")
        #expect(fixture.ended == 1)
    }

    @Test("A sustained hold delays the edit at most half a second and cannot refuse it")
    func sustainedPress() async {
        let fixture = Fixture()
        fixture.heldUntil = .seconds(20)
        #expect(await fixture.run() == ["initial"])
        #expect(fixture.writes == [.milliseconds(500)])
    }

    @Test("Cancellation during a retry wait preserves the earlier result and closes the retry")
    func cancellation() async {
        let fixture = Fixture()
        fixture.cancelWait = true
        fixture.retry = true
        #expect(await fixture.run() == ["initial"])
        #expect(fixture.writes == [.zero])
        #expect(fixture.ended == 1)
    }
}
