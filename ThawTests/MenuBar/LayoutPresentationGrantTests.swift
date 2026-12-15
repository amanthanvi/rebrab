//
//  LayoutPresentationGrantTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#8: a Layout or preview's Unlock is that presentation's own grant. It opens that presentation's
/// reads and Layout edits and nothing else, ends with it, and ends with a benign relock, a hard one, a lock turned on and
/// Zen's start. Through the gate's own code, on a scratch store and a hand-moved clock; nothing draws.
@MainActor
@Suite("Layout presentation grants", .timeLimit(.minutes(1)))
struct LayoutPresentationGrantTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults
    private static let secret = "com.example.secret:Item"
    private static let other = "com.example.other:Item"

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    private func gate(locking sections: [MenuBarSectionName] = [.hidden]) -> RevealGate {
        RevealLockFixture.gate(script, clock, defaults, locking: sections)
    }

    /// The placeholder's own Unlock in presentation id, in this process (no settings link).
    private func unlock(_ sections: [MenuBarSectionName], in id: UUID?, on gate: RevealGate) async {
        await LayoutBarLockedPlaceholder.unlock(sections, gate: gate, presentationID: id, remote: nil)
    }

    /// Whether moving the secret out of Hidden passes the controller's commit check as an edit made in id.
    private func movesOut(in id: UUID?, on gate: RevealGate) -> Bool {
        RevealLockPresentationScope.$activeID.withValue(id) { gate.allowsMove([Self.secret], to: .visible) }
    }

    @Test("Unlocking Layout A opens A alone: not Layout B, Search's lists, presses, swaps, gestures or the hiding plan")
    func unlockingDashboardADoesNotUnlockDashboardBSearchOrPhysicalHidingPlan() async {
        let gate = gate()
        RevealLockFixture.assign([Self.secret: .hidden, Self.other: .visible], in: defaults)
        let dashboardA = UUID(), dashboardB = UUID()
        gate.presentationOpened(dashboardA)
        gate.presentationOpened(dashboardB)
        await unlock([.hidden], in: dashboardA, on: gate)
        #expect(script.asked == 1)

        #expect(!gate.isLocked(.hidden, for: dashboardA), "A shows Hidden")
        #expect(gate.lockedSections(for: dashboardA).isEmpty)
        #expect(!gate.isScreened(Self.secret, for: dashboardA))
        #expect(movesOut(in: dashboardA, on: gate), "an edit made in A moves out of Hidden")

        #expect(gate.isLocked(.hidden, for: dashboardB), "B stays locked")
        #expect(gate.isScreened(Self.secret, for: dashboardB))
        #expect(!movesOut(in: dashboardB, on: gate))

        #expect(gate.isLocked(.hidden), "the global lock, which the hiding plan and every other surface read, stays")
        #expect(gate.lockedSections == [.hidden])
        #expect(gate.isScreened(Self.secret), "Search and every global list leave the item out")
        #expect(!gate.lockedSections(revealing: .hidden).isEmpty, "a bar reveal or the Rebrab Bar still asks")
        #expect(gate.needsItemGrant(Self.secret), "a press still needs its own grant")
        #expect(gate.immediateSwapAuthorization() == nil, "a swap still asks")
        #expect(gate.sectionGrants.isEmpty)
        #expect(gate.commitGate.snapshot().sectionGrants.isEmpty, "the press and plan mirror holds nothing")
        #expect(!gate.admits(revealing: .hidden, origin: .gesture) { /* Not run. */ }, "a gesture reveals nothing")
        #expect(!movesOut(in: nil, on: gate), "a move with no host (Search's, automatic work) is refused at the commit")
        #expect(!movesOut(in: UUID(), on: gate), "as is one in a host that never opened")
    }

    @Test("Two presentations' grants are independent, and each ends only with its own close; the bar's global grant stays")
    func independentGrantsInAAndBRevokeIndependentlyOnClose() async {
        let gate = gate(locking: [.hidden, .alwaysHidden])
        let layoutA = UUID(), previewB = UUID()
        gate.presentationOpened(layoutA)
        gate.presentationOpened(previewB)
        await unlock([.hidden], in: layoutA, on: gate)
        await unlock([.alwaysHidden], in: previewB, on: gate)
        #expect(script.asked == 2)
        #expect(!gate.isLocked(.hidden, for: layoutA) && gate.isLocked(.alwaysHidden, for: layoutA))
        #expect(!gate.isLocked(.alwaysHidden, for: previewB) && gate.isLocked(.hidden, for: previewB))
        #expect(await gate.unlock([.alwaysHidden]), "the bar reveals Always Hidden on its own grant")
        let barGrant = gate.sectionGrants[.alwaysHidden]
        let generation = gate.securityGeneration

        gate.presentationClosed(layoutA)
        #expect(gate.isLocked(.hidden, for: layoutA), "A's own grant ended with A")
        #expect(gate.presentations.grants[layoutA] == nil && gate.presentations.opening(of: layoutA) == nil)
        #expect(!gate.isLocked(.alwaysHidden, for: previewB), "B's did not")
        #expect(gate.sectionGrants[.alwaysHidden] == barGrant, "nor the bar's")
        #expect(gate.securityGeneration == generation)

        gate.presentationClosed(previewB)
        #expect(gate.presentations.grants.isEmpty)
        #expect(gate.sectionGrants[.alwaysHidden] == barGrant)
        #expect(!gate.isLocked(.alwaysHidden), "the bar's reveal stays unlocked through both closes")
    }

    @Test("A presentation closed, or closed and opened again, while its dialog is up gets nothing from the answer")
    func closingOrReopeningPresentationDuringPromptGrantsNothing() async {
        let gate = gate()
        let layout = UUID(), other = UUID()
        gate.presentationOpened(layout)
        script.holdsDialog = true
        let reopened = Task { await unlock([.hidden], in: layout, on: gate) }
        await RevealLockFixture.yield { script.asked == 1 }
        gate.presentationClosed(layout)
        gate.presentationOpened(layout)
        gate.presentationOpened(other)
        script.release(.granted)
        await reopened.value
        #expect(gate.isLocked(.hidden, for: layout), "the reopened presentation is a new opening, which never asked")
        #expect(gate.isLocked(.hidden, for: other))
        #expect(gate.presentations.grants.isEmpty)

        let closed = Task { await unlock([.hidden], in: other, on: gate) }
        await RevealLockFixture.yield { script.asked == 2 }
        gate.presentationClosed(other)
        script.release(.granted)
        await closed.value
        #expect(gate.presentations.grants.isEmpty, "an answer for a closed presentation installs nothing")
        #expect(gate.isLocked(.hidden) && gate.sectionGrants.isEmpty, "and nothing global")
    }

    @Test("A presentation grant runs out at its deadline at once, before the wake-up runs, and the wake-up waits for it")
    func presentationGrantExpiresBeforeWakeUpTimerFires() async {
        let gate = gate()
        RevealLockFixture.assign([Self.secret: .hidden], in: defaults)
        let layout = UUID()
        gate.presentationOpened(layout)
        let waitsBefore = clock.waits.count
        await unlock([.hidden], in: layout, on: gate)
        // The wake-up records its wait once its task runs.
        await RevealLockFixture.yield { clock.waits.count > waitsBefore }
        #expect(clock.waits.last == RevealGate.longestUnlock, "the wake-up was scheduled for the presentation's deadline")
        clock.advance(RevealGate.longestUnlock - .seconds(1))
        #expect(!gate.isLocked(.hidden, for: layout))
        #expect(movesOut(in: layout, on: gate))
        clock.advance(.seconds(1))
        #expect(gate.presentations.grants[layout] != nil, "the wake-up hasn't run")
        #expect(gate.isLocked(.hidden, for: layout), "read at its deadline, the grant counts for nothing")
        #expect(!movesOut(in: layout, on: gate), "an edit in the presentation is refused at the commit")
        let generation = gate.securityGeneration
        gate.expire()
        #expect(gate.presentations.grants.isEmpty, "the wake-up drops it")
        #expect(gate.securityGeneration == generation, "a grant running out ends only itself")
        #expect(gate.presentations.opening(of: layout) != nil, "the presentation stays open")
    }

    @Test("A benign relock (a section hid, a Rebrab Bar closed) ends presentations' grants for the sections it ends, without a new security generation")
    func benignRelockFromBarHideEndsPresentationGrantsWithoutBumpingSecurityGeneration() async {
        let gate = gate(locking: [.hidden, .alwaysHidden])
        RevealLockFixture.assign([Self.secret: .hidden], in: defaults)
        let layoutA = UUID(), layoutB = UUID()
        gate.presentationOpened(layoutA)
        gate.presentationOpened(layoutB)
        await unlock([.hidden, .alwaysHidden], in: layoutA, on: gate)
        await unlock([.hidden], in: layoutB, on: gate)
        let generation = gate.securityGeneration

        gate.relock(keeping: [.alwaysHidden])
        #expect(gate.isLocked(.hidden, for: layoutA) && gate.isLocked(.hidden, for: layoutB), "Hidden ended in both")
        #expect(!gate.isLocked(.alwaysHidden, for: layoutA), "the kept section stays")
        #expect(gate.presentations.grants[layoutB] == nil)
        #expect(gate.securityGeneration == generation)

        gate.relock()
        #expect(gate.isLocked(.alwaysHidden, for: layoutA))
        #expect(gate.presentations.grants.isEmpty)
        #expect(gate.securityGeneration == generation, "a benign relock never bumps the security generation")
        #expect(gate.presentations.opening(of: layoutA) != nil && gate.presentations.opening(of: layoutB) != nil, "both stay open")
        #expect(!movesOut(in: layoutA, on: gate))
    }

    @Test("A hard relock, a lock turned on, Zen's start and the app's ordered revocation each end every presentation grant")
    func hardRelockLockOnZenAndAppRevocationEndPresentationGrants() async {
        let gate = gate(locking: [.hidden, .alwaysHidden])
        let layout = UUID()
        gate.presentationOpened(layout)
        let endings: [(String, @MainActor () -> Void)] = [
            ("relockAndHide", { gate.relockAndHide() }),
            ("setLock(true)", { gate.setLock(true, .alwaysHidden) }),
            ("Zen's start", { gate.noteZenStarted() }),
            ("the app's revocation", { gate.noteAppRevocation() }),
        ]
        for (name, end) in endings {
            await unlock([.hidden], in: layout, on: gate)
            #expect(!gate.isLocked(.hidden, for: layout), "unlocked before \(name)")
            end()
            #expect(gate.presentations.grants.isEmpty, "\(name) ends it")
            #expect(gate.isLocked(.hidden, for: layout))
        }
    }

    @Test("A placeholder without its host's ID asks nothing and grants nothing; Simple Mode's host unlocks for itself")
    func simpleModeUnlockGrantsAndPlaceholderWithoutIDAsksNothing() async {
        let gate = gate()
        RevealLockFixture.assign([Self.secret: .hidden], in: defaults)
        await unlock([.hidden], in: nil, on: gate)
        await unlock([.hidden], in: UUID(), on: gate)
        #expect(script.asked == 0, "no host, or one that never registered: Unlock is inert")
        #expect(gate.sectionGrants.isEmpty && gate.presentations.grants.isEmpty)
        #expect(gate.isLocked(.hidden))

        let simpleMode = UUID()
        gate.presentationOpened(simpleMode)
        await unlock([.hidden], in: simpleMode, on: gate)
        #expect(script.asked == 1)
        #expect(!gate.isLocked(.hidden, for: simpleMode), "Simple Mode's bars show Hidden")
        #expect(movesOut(in: simpleMode, on: gate), "and can move out of it")
        #expect(gate.isLocked(.hidden), "for Simple Mode alone")
    }

    @Test("A Settings confirmation grants nothing after a relock, Zen's start or its presentation closing, and is cut to a full unlock from now")
    func settingsConfirmationRejectsSupersededGenerationOrClosedPresentationAndClampsHostDeadline() async {
        let child = gate()
        let preview = UUID()
        child.presentationOpened(preview)
        func confirmed(by deadline: Duration, during interference: @escaping @MainActor () -> Void = {}) async {
            await child.unlockForPresentation([.hidden], presentationID: preview) {
                interference()
                return RevealGate.UnlockConfirmation(granted: true, deadline: clock.start + clock.elapsed + deadline, lockEpoch: child.settings.epoch)
            }
        }

        await confirmed(by: .seconds(3600))
        let clamped = child.presentations.grants[preview]?[.hidden]
        #expect(clamped?.deadline == clock.start + clock.elapsed + RevealGate.longestUnlock, "an hour-long reply is cut to the longest unlock")
        clock.advance(RevealGate.longestUnlock)
        #expect(child.isLocked(.hidden, for: preview), "and runs out then")
        child.expire()

        await confirmed(by: .seconds(60)) { child.relockAndHide(because: "superseded") }
        #expect(child.presentations.grants.isEmpty, "a reply across a new security generation grants nothing")
        await confirmed(by: .seconds(60)) { child.noteZenStarted() }
        #expect(child.presentations.grants.isEmpty, "nor one across Zen's start")
        await confirmed(by: .seconds(60)) { child.presentationClosed(preview) }
        #expect(child.presentations.grants.isEmpty, "nor one for a presentation that closed meanwhile")
        child.presentationOpened(preview)
        await confirmed(by: .seconds(60))
        #expect(child.presentations.grants[preview]?[.hidden]?.deadline == clock.start + clock.elapsed + .seconds(60), "a shorter reply keeps its own deadline")
        #expect(child.isLocked(.hidden), "and the settings process's global lock never opens")
        #expect(script.asked == 0)
    }

    @Test("An automatic task started inside a Layout edit holds none of its host; the edit's own tasks do")
    func automaticTaskStripsPresentationScope() async {
        let gate = gate()
        RevealLockFixture.assign([Self.secret: .hidden], in: defaults)
        let layout = UUID()
        gate.presentationOpened(layout)
        await unlock([.hidden], in: layout, on: gate)
        var explicit: (id: UUID?, allowed: Bool)?
        var automatic: (id: UUID?, allowed: Bool)?
        await RevealLockPresentationScope.$activeID.withValue(layout) {
            await ExplicitLayoutEdit.task {
                explicit = (RevealLockPresentationScope.activeID, gate.allowsMove([Self.secret], to: .visible))
            }.value
            await ExplicitLayoutEdit.automaticTask {
                automatic = (RevealLockPresentationScope.activeID, gate.allowsMove([Self.secret], to: .visible))
            }.value
        }
        #expect(explicit?.id == layout && explicit?.allowed == true)
        #expect(automatic != nil)
        #expect(automatic?.id == nil)
        #expect(automatic?.allowed == false)
    }

    @Test("An edit in an unlocked presentation moves out of its section while it stays open and unlocked, and not once it closes or relocks")
    func dragInsideUnlockedPresentationPassesUntilItClosesOrRelocks() async {
        let gate = gate()
        RevealLockFixture.assign([Self.secret: .hidden], in: defaults)
        let layout = UUID()
        gate.presentationOpened(layout)
        await unlock([.hidden], in: layout, on: gate)
        #expect(movesOut(in: layout, on: gate))
        #expect(gate.needsMoveAuthorization(moving: [Self.secret: .visible]), "outside the host, a move asks")
        #expect(RevealLockPresentationScope.$activeID.withValue(layout) { !gate.needsMoveAuthorization(moving: [Self.secret: .visible]) })

        gate.presentationClosed(layout)
        #expect(!movesOut(in: layout, on: gate), "closed mid-seating, the commit refuses")

        gate.presentationOpened(layout)
        await unlock([.hidden], in: layout, on: gate)
        #expect(movesOut(in: layout, on: gate))
        gate.relock()
        #expect(!movesOut(in: layout, on: gate), "relocked mid-seating, the commit refuses")
    }
}
