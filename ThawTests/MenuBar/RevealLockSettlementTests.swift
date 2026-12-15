//
//  RevealLockSettlementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, #108's last council settlement: the coordinator's generations, moves, link routes and lists, each
/// through the code the app runs.
/// On a scratch store: an AppState writes Defaults (the hidden sidebar panes, the failure ledger). Ten minutes,
/// since a time limit counts the wait at the store's gate, which a full run makes minutes long.
@MainActor
@Suite("Reveal lock settlement", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct RevealLockSettlementTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    private func gate(locking sections: [MenuBarSectionName] = [.hidden]) -> RevealGate {
        RevealLockFixture.gate(script, clock, defaults, locking: sections)
    }

    // MARK: Finding 4: the coordinator

    @Test("An answer to a dialog raised before a relock grants nothing, and a later request asks for itself")
    func answerBindsToItsGeneration() async {
        let gate = gate()
        script.holdsDialog = true
        let first = Task { await gate.unlocking([.hidden], origin: .request) }
        await RevealLockFixture.yield { script.asked == 1 }
        gate.relockAndHide()
        let second = Task { await gate.unlocking([.hidden], origin: .request) }
        await RevealLockFixture.yield { false }
        script.release(.granted)
        #expect(!(await first.value))
        await RevealLockFixture.yield { script.asked == 2 }
        #expect(script.asked == 2, "the later request raised its own dialog")
        #expect(gate.isLocked(.hidden))
        script.release(.granted)
        #expect(await second.value)
    }

    @Test("A cancel with a turn-off already waiting: the pause is the reveal's, and the turn-off still asks")
    func cancelWithTurnOffWaiting() async {
        let gate = gate()
        script.holdsDialog = true
        let reveal = Task { await gate.unlocking([.hidden], origin: .request) }
        await RevealLockFixture.yield { script.asked == 1 }
        let turnOff = Task { await gate.mayTurnOff() }
        await RevealLockFixture.yield { false }
        script.release(.cancelled)
        #expect(!(await reveal.value))
        await RevealLockFixture.yield { script.asked == 2 }
        #expect(script.asked == 2, "the cancel's pause doesn't refuse a request for another purpose")
        script.release(.granted)
        #expect(await turnOff.value)
    }

    // MARK: Finding 2: moves

    @Test("A move out of a locked section asks, runs once under its capability, which unlocks nothing and ends with it")
    func moveAuthorization() async {
        RevealLockFixture.assign(["com.mixed:H": .hidden, "com.mixed:A": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        #expect(!gate.allowsMove(["com.mixed:A"], to: .visible), "the commit refuses a write out of a locked section")
        #expect(gate.allowsMove(["com.mixed:A"], to: .alwaysHidden))
        #expect(gate.allowsMove(["com.mixed:H"], to: .visible), "an unlocked item moves without asking")
        #expect(!gate.allowsMove(["com.mixed:U"], to: .visible), "an unassigned sibling's move is refused by its app's locked section")
        #expect(gate.lockedSources(ofMoving: ["com.mixed:U"]) == [.alwaysHidden], "and its check asks for that section")

        var moved = 0
        // Move All from the app's unlocked item takes its locked sibling too.
        gate.authorizingMove(moving: ["com.mixed:H": .visible, "com.mixed:A": .visible]) {
            #expect(gate.allowsMove(["com.mixed:A"], to: .visible), "inside the move, its capability covers it")
            #expect(!gate.allowsMove(["com.mixed:A"], to: .hidden), "and only to the section it was asked for")
            #expect(gate.isLocked(.alwaysHidden), "a capability opens no section")
            moved += 1
        }
        await RevealLockFixture.yield { moved == 1 }
        #expect(moved == 1)
        #expect(script.asked == 1)
        #expect(!gate.allowsMove(["com.mixed:A"], to: .visible), "the capability ends with the move")

        script.outcomes = [.dismissed]
        gate.authorizingMove(moving: ["com.mixed:A": .visible]) { moved += 1 }
        await RevealLockFixture.yield { script.asked == 2 }
        await RevealLockFixture.yield { false }
        #expect(moved == 1, "an undo or move that isn't granted doesn't run")
    }

    @Test("move-item through the handler: no move before a grant, and none of Hidden opens for an authorized one")
    func urlMoveThroughTheHandler() async throws {
        RevealLockFixture.assign(["com.example.a:Item-0": .hidden], in: defaults)
        let gate = gate()
        let fake = FakeLauncherEnvironment()
        var environment = fake.environment
        let base = environment.moveItems
        var covered: [Bool] = []
        // The live environment's own wrapper, around the fake's move.
        environment.moveItems = { command in
            await SettingsURIHandler.LauncherEnvironment.authorizedMove(command, gate: gate) {
                covered.append(gate.allowsMove(["com.example.a:Item-0"], to: .visible) && gate.isLocked(.hidden))
                return await base($0)
            }
        }
        let url = try #require(URL(string: "rebrab://move-item?item-id=com.example.a%3AItem-0&section=visible"))
        let request = try #require(LauncherURIRequest(url: url))
        let sender = SettingsURISender(bundleIdentifier: "com.example.launcher", teamIdentifier: nil, codeHash: nil)

        script.holdsDialog = true
        let first = Task { await SettingsURIHandler.handleLauncherRequest(request, sender: sender, environment: environment) }
        await RevealLockFixture.yield { script.asked == 1 }
        #expect(fake.moves.isEmpty, "nothing moves before the answer")
        script.release(.cancelled)
        await first.value
        #expect(fake.moves.isEmpty, "nor after a cancel")

        clock.advance(RevealGate.pauseAfterCancel)
        script.holdsDialog = false
        await SettingsURIHandler.handleLauncherRequest(request, sender: sender, environment: environment)
        #expect(fake.moves.count == 1)
        #expect(covered == [true], "it ran under its capability, with Hidden still locked")
        #expect(gate.isLocked(.hidden))
        #expect(!gate.allowsMove(["com.example.a:Item-0"], to: .visible), "the capability ended with the move")
    }

    // MARK: Finding 6: proxy-press

    @Test("proxy-press opens only the item it checked, after the answer, through its own call site")
    func proxyPressThroughItsCallSite() async {
        RevealLockFixture.assign(["com.solo:S": .hidden, "com.open:O": .visible], in: defaults)
        let gate = gate()
        script.holdsDialog = true
        var pressed = [String?]()
        let press = Task {
            await AppDelegate.proxyPress(candidates: ["com.solo:S"], bundle: "com.solo", gate: gate) { pressed.append($0); return true }
        }
        await RevealLockFixture.yield { script.asked == 1 }
        #expect(pressed.isEmpty, "nothing is pressed before the answer")
        script.release(.granted)
        #expect(await press.value)
        #expect(pressed == ["com.solo:S"], "the authorized item is the one pressed, never the app by its PID")

        #expect(await AppDelegate.proxyPress(candidates: ["com.open:O"], bundle: "com.open", gate: gate) { pressed.append($0); return true })
        #expect(pressed.last == "com.open:O", "with a lock on, even an unlocked app's press is by its one checked item")
        #expect(!(await AppDelegate.proxyPress(candidates: [], bundle: "com.unlisted", gate: gate) { pressed.append($0); return true }))
        #expect(pressed.count == 2)
    }

    // MARK: Finding 6: swaps

    @Test("A lock turned on while a swap waits stops its commit")
    func swapStopsAtARelock() async throws {
        let gate = gate()
        let auth = try #require(await gate.authorizeSwap())
        #expect(gate.allowsSwapCommit(auth))
        gate.relockAndHide()
        #expect(!gate.allowsSwapCommit(auth), "no commit after a real relock")

        gate.setLock(false, .hidden)
        let unlocked = try #require(gate.immediateSwapAuthorization())
        #expect(gate.allowsSwapCommit(unlocked))
        gate.setLock(true, .hidden)
        #expect(!gate.allowsSwapCommit(unlocked), "nor for one that didn't ask once Hidden is locked")
    }

    // MARK: Finding 5: one dialog across both processes

    @Test("A Settings preview's Unlock asks the app's coordinator; the settings process's own evaluator is never called")
    func previewUnlockAsksTheApp() async throws {
        let appGate = gate()
        let childScript = RevealLockScript()
        let childGate = RevealLockFixture.gate(childScript, clock, try RevealLockFixture.defaults(), locking: [.hidden])
        let feature = RevealLockSettingsLink.app { appGate }
        let confirm = try #require(feature.requests[RevealLockSettingsLink.confirm])
        let id = UUID()
        childGate.presentationOpened(id)
        script.holdsDialog = true
        let unlock = Task {
            await childGate.unlockForPresentation([.hidden], presentationID: id) {
                (try? await confirm(Data()))
                    .flatMap { SettingsLinkPayload.decode(RevealGate.UnlockConfirmation.self, from: $0) }
                    ?? .denied
            }
        }
        await RevealLockFixture.yield { script.asked == 1 }
        script.release(.granted)
        await unlock.value
        #expect(!childGate.isLocked(.hidden, for: id), "the preview shows its items")
        #expect(childGate.isLocked(.hidden), "and only the preview: the settings process's own lists stay locked (06#8)")
        #expect(appGate.isLocked(.hidden), "the app granted nothing for a preview")
        #expect(childScript.asked == 0)
        childGate.presentationClosed(id)
        #expect(childGate.isLocked(.hidden, for: id), "closing the preview ends it")
    }

    @Test("A Layout closed while its Unlock dialog is up gets no grant from the answer")
    func layoutClosedDuringPrompt() async {
        let gate = gate()
        let id = UUID()
        gate.presentationOpened(id)
        script.holdsDialog = true
        let unlock = Task { await gate.unlockForPresentation([.hidden], presentationID: id) }
        await RevealLockFixture.yield { script.asked == 1 }
        gate.presentationClosed(id)
        script.release(.granted)
        await unlock.value
        #expect(gate.isLocked(.hidden) && gate.isLocked(.hidden, for: id))
        #expect(gate.presentations.grants.isEmpty)
    }

    // MARK: Finding 3: lists

    @Test("The hidden-items snippet lists no item behind a lock, by assignment, with Always Hidden switched off")
    func snippetScreensByAssignment() {
        let appState = AppState()
        let gate = gate(locking: [.alwaysHidden])
        appState.menuBarManager.revealGate = gate
        appState.settings.layout.enableAlwaysHiddenSection = false
        let shown = RevealGateTests.item("com.shown", "Shown")
        let buried = RevealGateTests.item("com.buried", "Buried")
        appState.itemManager.itemCache[.hidden] = [shown, buried]
        RevealLockFixture.assign([shown.uniqueIdentifier: .hidden, buried.uniqueIdentifier: .alwaysHidden], in: defaults)
        // The snippet reads the published listing, as every list does: a live controller buckets items by the record.
        appState.menuBarManager.sectionController = RebrabSectionController(
            context: nil, hider: RevealLockListsNoopHider(), defaults: defaults, ownBundleIDs: []
        )
        #expect(HiddenMenuBarItemsSnippet.listing(in: appState).rows.map(\.id) == [shown.uniqueIdentifier])
    }

    @Test("Layout's Hidden bar is covered while Always Hidden is switched off and locked")
    func layoutBarCovers() {
        #expect(LayoutBar.coveringLockedSection(section: .hidden, alwaysHiddenEnabled: false, locked: [.alwaysHidden]) == .alwaysHidden)
        #expect(LayoutBar.coveringLockedSection(section: .hidden, alwaysHiddenEnabled: true, locked: [.alwaysHidden]) == nil)
        #expect(LayoutBar.coveringLockedSection(section: .visible, alwaysHiddenEnabled: false, locked: [.hidden, .alwaysHidden]) == nil)
    }

    @Test("Opening an item already on the bar doesn't ask, even when its app has a locked item")
    func noNeedlessAsking() {
        RevealLockFixture.assign(["com.split:V": .visible, "com.split:A": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        #expect(!gate.needsItemGrant("com.split:V"))
        #expect(gate.needsItemGrant("com.split:A"))
    }
}
