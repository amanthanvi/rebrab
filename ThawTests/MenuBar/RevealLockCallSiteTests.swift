//
//  RevealLockCallSiteTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056 at the call sites (council round 1, finding 14): each origin's path into the reveal lock, with a
/// recording controller and a scripted evaluator. Every dialog is cancelled, so nothing is revealed and no status item
/// is made; that a granted request goes ahead is RevealGateTests' part.
/// On a scratch store: each test's AppState writes Defaults (the hidden sidebar panes, the failure ledger). Ten minutes,
/// since a time limit counts the wait at the store's gate, which a full run makes minutes long.
@MainActor
@Suite("Reveal lock at the call sites", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct RevealLockCallSiteTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults
    private let appState = AppState()
    private let controller = RecordingSectionController()
    private let gate: RevealGate

    init() throws {
        defaults = try RevealLockFixture.defaults()
        gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
        script.outcomes = Array(repeating: .dismissed, count: 10)
        appState.menuBarManager.sectionController = controller
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
    }

    private func section(_ name: MenuBarSectionName) -> MenuBarSection {
        let section = MenuBarSection(name: name)
        section.appState = appState
        return section
    }

    @Test("The Rebrab icon (showing Visible) asks while Hidden is locked, inline or in the Rebrab Bar, and reveals nothing unanswered")
    func iconAsks() async {
        let visible = section(.visible)
        visible.toggle(origin: .request)
        await RevealLockFixture.yield { script.asked == 1 }
        #expect(script.asked == 1)
        visible.show(forcingInline: true, origin: .request)
        await RevealLockFixture.yield { script.asked == 2 }
        #expect(script.asked == 2, "the check comes before the inline or Rebrab Bar choice")
        #expect(controller.shownSections.isEmpty)
    }

    @Test("A hover, a scroll or Rebrab's own reveal (Zen restore, module holds) of a locked section asks nothing and reveals nothing")
    func passiveOriginsDoNothing() async {
        let hidden = section(.hidden)
        hidden.show(origin: .gesture)
        hidden.show()
        section(.alwaysHidden).show()
        await RevealLockFixture.yield { false }
        #expect(script.asked == 0)
        #expect(controller.shownSections.isEmpty)
    }

    @Test("Always Show doesn't present a locked section")
    func alwaysShowRefused() {
        appState.menuBarManager.presentAlwaysShowTarget(.hidden)
        #expect(controller.shownSections.isEmpty)
        appState.menuBarManager.presentAlwaysShowTarget(.alwaysHidden)
        #expect(controller.shownSections.isEmpty)
        #expect(script.asked == 0)
    }

    /// Council round 1, finding 2.
    @Test("A swap asks while Hidden is locked and doesn't run unanswered")
    func swapAsks() async {
        #expect(!appState.menuBarManager.requestSwap())
        await RevealLockFixture.yield { script.asked == 1 }
        #expect(script.asked == 1)
        #expect(!appState.menuBarManager.isSwapped)
    }

    /// Council round 2, finding 4: the swap isn't a reveal, so its grant ends with it.
    @Test("A swap that runs or is refused after the dialog leaves Hidden locked again", arguments: [true, false])
    func swapEndsItsGrant(swapRuns: Bool) async {
        script.outcomes = [.granted]
        var swaps = 0
        #expect(!appState.menuBarManager.requestSwap { swaps += 1; return swapRuns })
        await RevealLockFixture.yield { swaps == 1 }
        await RevealLockFixture.yield { false }
        #expect(swaps == 1)
        #expect(gate.isLocked(.hidden))
    }

    /// #184's v1 (plan §6, test 7): a Present behind a lock, from search's "show without clicking".
    @Test("A Present of a locked item asks; a denial presents nothing, and a grant ends with the conceal")
    func presentAsks() async {
        let buried = RevealGateTests.item("com.buried", "Buried")
        let key = SectionLayoutRecord.key(buried.uniqueIdentifier)
        RevealLockFixture.assign([buried.uniqueIdentifier: .hidden], in: defaults)
        script.outcomes = [.dismissed]
        MenuBarSearchItemActions.showWithoutClicking(buried, appState: appState)
        await RevealLockFixture.yield { script.asked == 1 }
        await RevealLockFixture.yield { false }
        #expect(script.asked == 1)
        #expect(controller.temporaryReveals.isEmpty, "a denial leaves presenting as it was")
        #expect(!gate.isOpenedItem(key))

        script.outcomes = [.granted]
        MenuBarSearchItemActions.showWithoutClicking(buried, appState: appState)
        await RevealLockFixture.yield { controller.temporaryReveals.count == 1 }
        #expect(script.asked == 2)
        #expect(controller.temporaryReveals == [buried.uniqueIdentifier])
        #expect(controller.scheduledConceals == [buried.uniqueIdentifier])
        #expect(gate.isOpenedItem(key), "only the item is let through")
        #expect(gate.isLocked(.hidden))

        // The conceal reaches the gate through the app's context (presentationEnded), which ends that exact grant ID.
        let grantID = controller.temporaryRevealGrantIDs.last ?? nil
        #expect(grantID != nil)
        AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution()).presentationEnded(
            key,
            grantID: grantID
        )
        #expect(!gate.isOpenedItem(key))
        #expect(gate.needsItemGrant(buried.uniqueIdentifier), "the next Present asks again")
    }

    @Test("The Rebrab Bar and its preview list nothing of a locked section, and a folder leaves out its locked members")
    func rebrabBarScreened() {
        let shown = RevealGateTests.item("com.shown", "Shown")
        let buried = RevealGateTests.item("com.buried", "Buried")
        appState.itemManager.itemCache[.visible] = [shown]
        appState.itemManager.itemCache[.hidden] = [buried]
        RevealLockFixture.assign([shown.uniqueIdentifier: .visible, buried.uniqueIdentifier: .hidden], in: defaults)
        let manager = appState.menuBarManager
        #expect(ThawBarItems.items(in: .hidden, itemManager: appState.itemManager, menuBarManager: manager).all.isEmpty)
        let folder = ThawBarItems.items(
            in: .visible,
            folderMembers: [shown.uniqueIdentifier, buried.uniqueIdentifier],
            itemManager: appState.itemManager,
            menuBarManager: manager
        )
        #expect(!folder.all.contains(buried))
    }

    @Test("The profile preview lists a locked item's move without its name or icon, and keeps the count")
    func profilePreviewScreened() {
        var diff = ProfileLayoutDiff()
        diff.moves = [
            .init(item: .init(id: "com.buried:B", bundleID: "com.buried", title: "Buried"), from: "hidden", to: "visible"),
            .init(item: .init(id: "com.shown:S", bundleID: "com.shown", title: "Shown"), from: "visible", to: "hidden"),
        ]
        let screened = diff.screened { $0 == "com.buried:B" }
        #expect(screened.moves.count == 2)
        #expect(screened.moves[0].item.title != "Buried")
        #expect(screened.moves[0].item.bundleID.isEmpty)
        #expect(screened.moves[1] == diff.moves[1])
    }
}
