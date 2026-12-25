//
//  SectionOwnershipTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Testing
@testable import Thaw

/// The app's section holds on a real menu bar manager whose controller is a recording fake, with each reveal published
/// as the live controller publishes it: a hold's inside its module-hold call, anyone else's outside it.
@MainActor
final class HeldHiddenWorld {
    let appState = AppState()
    let controller = RecordingSectionController()
    let revealed = PassthroughSubject<MenuBarSectionName?, Never>()
    var holdShows = 0
    var manager: MenuBarManager { appState.menuBarManager }

    init() {
        // These are holds and reveals in the menu bar.
        appState.opensHiddenItemsInMenuBar()
        controller.hiddenSections = [.hidden, .alwaysHidden]
        manager.sectionController = controller
        manager.revealAttribution.observe(revealed.eraseToAnyPublisher())
        // Setup would give these their app state; a section reads the bar and the reveal gate through it.
        appState.hidEventManager.appState = appState
        for section in manager.sections {
            section.attachForTesting(appState)
        }
    }

    lazy var holds = HeldSectionReveals.make(for: manager) { [unowned self] _, _ in
        holdShows += 1
        publish(.hidden)
    }

    /// The bar shows section, revealed by whoever is calling.
    func publish(_ section: MenuBarSectionName?) {
        controller.revealedSection = section
        controller.hiddenSections = switch section {
        case .hidden?: [.alwaysHidden]
        case .alwaysHidden?, .visible?: []
        case nil: [.hidden, .alwaysHidden]
        }
        revealed.send(section)
    }

    /// The person opens or closes a section themselves.
    func person(_ section: MenuBarSectionName?) {
        publish(section)
    }

    /// The controller's own close, which the recording fake only counts.
    var closes: Int { controller.hideCount }
}

/// B06 (#416, r3 §4.1): the last hold's release closes only a Hidden the holds opened and still own: not Always
/// Hidden, a Rebrab Bar panel or any grant, and never one the person opened or took.
@MainActor
@Suite("A section hold withdraws only its own Hidden (B06)", .serialized, .scratchDefaults)
struct SectionOwnershipTests {
    @Test("The last release closes the holds' own Hidden through the controller, keeping a live lock grant")
    func holdOnlyHiddenClosesAndKeepsGrants() async throws {
        let world = HeldHiddenWorld()
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        world.manager.revealGate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.hidden, .alwaysHidden])
        #expect(await world.manager.revealGate.unlock([.alwaysHidden]), "a live independent grant")
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 1 && world.manager.holdOwnsHiddenReveal)
        world.holds.release(for: "com.example.a")
        #expect(world.closes == 1)
        #expect(!world.manager.revealGate.isLocked(.alwaysHidden), "no relock")
    }

    @Test("A Hidden the person opened before the hold, or reopened during it, stays when the hold ends")
    func personsHiddenStays() {
        let world = HeldHiddenWorld()
        world.person(.hidden)
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 0, "already on the bar")
        world.holds.release(for: "com.example.a")
        #expect(world.closes == 0)

        let reopened = HeldHiddenWorld()
        reopened.holds.hold(for: "com.example.a")
        reopened.person(nil)
        reopened.person(.hidden)
        reopened.holds.release(for: "com.example.a")
        #expect(reopened.closes == 0, "the reopen was the person's")
    }

    @Test("The person opens, closes, and a later hold opens it: that reveal is the hold's, and its end closes it")
    func laterHoldOpenConceals() {
        let world = HeldHiddenWorld()
        world.person(.hidden)
        world.holds.hold(for: "com.example.a")
        world.person(nil)
        world.holds.hold(for: "com.example.b")
        #expect(world.holdShows == 1)
        world.holds.release(for: "com.example.a")
        world.holds.release(for: "com.example.b")
        #expect(world.closes == 1)
    }

    @Test("Always Hidden opened during the hold stays when the hold ends")
    func alwaysHiddenStays() {
        let world = HeldHiddenWorld()
        world.holds.hold(for: "com.example.a")
        world.person(.alwaysHidden)
        world.holds.release(for: "com.example.a")
        #expect(world.closes == 0)
    }

    @Test("A reveal the person asked for while a hold shows Hidden takes it once the lock lets it; a refused ask takes nothing")
    func takeoverPassesTheLock() async throws {
        // Unlocked: the ask goes through, and the reveal is the person's.
        let open = HeldHiddenWorld()
        open.holds.hold(for: "com.example.a")
        open.manager.section(withName: .hidden)?.show(origin: .request)
        #expect(!open.manager.holdOwnsHiddenReveal)
        open.holds.release(for: "com.example.a")
        #expect(open.closes == 0)

        // Locked, and the person hasn't answered: the attempt takes nothing.
        let locked = HeldHiddenWorld()
        let script = RevealLockScript()
        script.holdsDialog = true
        defer { script.abort() }
        let defaults = try RevealLockFixture.defaults()
        locked.manager.revealGate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.hidden])
        locked.holds.hold(for: "com.example.a")
        locked.manager.section(withName: .hidden)?.show(origin: .request)
        #expect(locked.manager.holdOwnsHiddenReveal, "an attempted takeover is no proof")
        locked.holds.release(for: "com.example.a")
        #expect(locked.closes == 1)
    }

    @Test("An unrelated Rebrab Bar panel stays open when the hold ends")
    func unrelatedBarStays() throws {
        let world = HeldHiddenWorld()
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        world.holds.hold(for: "com.example.a")
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: []))
        world.holds.release(for: "com.example.a")
        #expect(world.closes == 1 && panel.isVisible, "the folder stays")
    }

    @Test("A hold made while a section panel shows Hidden is parked: registered, showing nothing, and no brake on its rehide")
    func parkedBehindAPanel() throws {
        let world = HeldHiddenWorld()
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 0 && world.holds.isHeld)
        #expect(HeldSectionReveals.mayConceal(.hidden), "the panel keeps its own rehide")
        #expect(!HeldSectionReveals.revealAgainIfHeld(.hidden) || world.holdShows == 0, "nor does a refresh force it inline")
    }

    // MARK: B06, the brake (review B1): a live hold keeps Hidden back from the automatic rehide, whoever opened it

    /// The automatic rehide of Hidden: the live rehide controller's own closure.
    private func rehide(_ world: HeldHiddenWorld) {
        RehideController.Environment.live(appState: world.appState).hideHiddenSection()
    }

    @Test("A Hidden the person opened before a hold stays when the automatic rehide fires during the hold")
    func personsHiddenSurvivesTheRehide() {
        let world = HeldHiddenWorld()
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.person(.hidden)
        world.holds.hold(for: "com.example.a")
        rehide(world)
        #expect(world.closes == 0 && world.controller.revealedSection == .hidden)
    }

    @Test("A hold's Hidden that a gesture and a request then took over stays when the automatic rehide fires")
    func takenOverHiddenSurvivesTheRehide() {
        let world = HeldHiddenWorld()
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        let hidden = world.manager.section(withName: .hidden)
        hidden?.show(origin: .gesture)
        hidden?.show(origin: .request)
        #expect(!world.manager.holdOwnsHiddenReveal, "taken over")
        rehide(world)
        #expect(world.closes == 0 && world.controller.revealedSection == .hidden)
    }

    @Test("A hold parked behind a section panel comes back when the panel closes on its own; not after a close by hand, under Zen or a withdrawal",
          arguments: ["closes", "rehide", "outside click", "Esc", "toggle", "second click", "Zen", "withdrawn"])
    func parkedHoldComesBackAfterThePanel(after: String) async throws {
        let world = HeldHiddenWorld()
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 0 && world.holds.waitsBehindPanel, "parked")
        switch after {
        case "rehide":
            // The panel's own rehide: the held Hidden waits, so it doesn't keep the rehide back.
            rehide(world)
        case "outside click":
            panel.hide()
        case "Esc":
            panel.hideByHand()
        case "toggle":
            world.manager.section(withName: .hidden)?.toggle()
        case "second click":
            // A second click or Option-click on empty bar space: revealSection's hide branch (R472d S8).
            world.appState.hidEventManager.revealSection(.hidden)
        case "Zen":
            // Zen's start closes the panel itself.
            world.manager.activateZenMode()
        case "withdrawn":
            let registrations = PrivacyRegistrations(items: { nil }, section: { world.holds }, spaces: { nil }, isBuiltIn: { _ in false })
            registrations.withdraw(.family("com.example.a")).reconcile()
            panel.close()
        default:
            panel.close()
        }
        #expect(!panel.isVisible)
        // The reconcile runs on the next turn, after the close.
        for _ in 0 ..< 20 where world.holdShows == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let comesBack = ["closes", "rehide", "outside click"].contains(after)
        #expect(world.holdShows == (comesBack ? 1 : 0), "\(after)")
        #expect(world.holds.isHeld == (after != "withdrawn"))
    }

    @Test("A panel that displaces the hold's own inline Hidden leaves the hold waiting behind it, and its close brings it back")
    func displacedHoldWaitsAndComesBack() async throws {
        let world = HeldHiddenWorld()
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.manager.holdOwnsHiddenReveal)
        let screen = try #require(NSScreen.main)
        // Always Hidden opens in the Rebrab Bar; the stub stands in for the panel, so nothing is shown.
        MenuBarSection.$rebrabBarForTesting.withValue({ _ in }) {
            world.manager.section(withName: .alwaysHidden)?.presentInRebrabBar(on: screen, triggeredByHotkey: nil, in: world.manager)
        }
        #expect(world.holds.waitsBehindPanel, "displaced, so it waits")
        world.publish(nil)
        // That panel closes on its own.
        world.manager.reconcileParkedHold()
        for _ in 0 ..< 20 where world.holdShows == 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(world.holdShows == 2 && !world.holds.waitsBehindPanel)
    }

    @Test("A hold the person closed inline doesn't come back when an unrelated Always Hidden panel closes")
    func handClosedHoldStaysAfterAnUnrelatedPanel() async throws {
        let world = HeldHiddenWorld()
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 1)
        world.person(nil)
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .alwaysHidden, on: screen))
        #expect(!world.holds.waitsBehindPanel, "this panel parked nothing")
        panel.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(world.holdShows == 1, "the person's close stands")
    }

    @Test("A hold made while a folder is open waits behind it without closing it, and comes back when it closes")
    func holdWaitsBehindAFolder() async throws {
        let world = HeldHiddenWorld()
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: []))
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 0 && panel.isVisible, "the folder stays")
        panel.close()
        for _ in 0 ..< 20 where world.holdShows == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(world.holdShows == 1)
    }

    @Test("A second click on the open folder's icon is a close by hand: a hold waiting behind the folder stays closed")
    func folderReClickKeepsTheHoldClosed() async throws {
        let world = HeldHiddenWorld()
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: ["com.example.member"]))
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.holds.waitsBehindPanel, "waits behind the folder")
        #expect(GroupFolders.closeIfShowing(["com.example.member"], panel: panel))
        #expect(!panel.isVisible)
        try await Task.sleep(for: .milliseconds(100))
        #expect(world.holdShows == 0, "the person's close stands")
    }

    // MARK: S9: a wait ended by an inline show

    @Test("An inline show that closes the panel a hold waits behind ends the wait, and the rehide never closes that held Hidden")
    func inlineShowEndsTheWait() async throws {
        let world = HeldHiddenWorld()
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .alwaysHidden, on: screen))
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 0 && world.holds.waitsBehindPanel, "waits behind Always Hidden")
        // The person shows Hidden inline, as Rebrab's icon or the hotkey does: the Bar closes, then the reveal publishes.
        panel.close()
        world.person(.hidden)
        let closed = world.closes
        // The turn before the return runs: the wait is still set, but no panel is up.
        rehide(world)
        #expect(world.closes == closed, "held before the return runs")
        try await Task.sleep(for: .milliseconds(100))
        #expect(!world.holds.waitsBehindPanel, "shown already, so the wait ends")
        rehide(world)
        #expect(world.closes == closed && world.controller.revealedSection == .hidden)
    }

    // MARK: N11: a displaced held Hidden waits whoever opened it

    @Test("A held Hidden the person opened, displaced by a panel, comes back when that panel closes on its own")
    func displacedPersonsHiddenComesBack() async throws {
        let world = HeldHiddenWorld()
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.person(.hidden)
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 0 && !world.manager.holdOwnsHiddenReveal, "the person's")
        let screen = try #require(NSScreen.main)
        MenuBarSection.$rebrabBarForTesting.withValue({ _ in }) {
            world.manager.section(withName: .alwaysHidden)?.presentInRebrabBar(on: screen, triggeredByHotkey: nil, in: world.manager)
        }
        #expect(world.holds.waitsBehindPanel, "displaced, so it waits")
        world.publish(nil)
        world.manager.reconcileParkedHold()
        for _ in 0 ..< 20 where world.holdShows == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(world.holdShows == 1 && world.controller.revealedSection == .hidden)
    }

    // MARK: S7: the Smart rehide's every-section pass

    /// Smart rehide's pass over every section: the live rehide controller's own closure.
    private func rehideEverySection(_ world: HeldHiddenWorld) {
        RehideController.Environment.live(appState: world.appState).hideEverySection()
    }

    @Test("The every-section rehide leaves a held inline Hidden open: Visible's close is held back with it")
    func everySectionRehideKeepsAHeldHidden() {
        let world = HeldHiddenWorld()
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        rehideEverySection(world)
        #expect(world.closes == 0 && world.controller.revealedSection == .hidden)
    }

    @Test("The every-section rehide still closes an Always Hidden shown inline over a held Hidden, and relocks its grant")
    func everySectionRehideStillClosesAlwaysHidden() async throws {
        let world = HeldHiddenWorld()
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        world.manager.revealGate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.alwaysHidden])
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(await world.manager.revealGate.unlock([.alwaysHidden]))
        world.person(.alwaysHidden)
        rehideEverySection(world)
        #expect(world.closes >= 1, "Always Hidden closes as it would")
        #expect(world.manager.revealGate.isLocked(.alwaysHidden), "and its grant ends")
    }
}

/// A real Rebrab Bar panel for a test, kept off every screen and never key (B-W): it is ordered in only through
/// `SettingsURIApprovalAlert.keepOffScreen`, so it counts as shown while nothing of it reaches the person's screen.
@MainActor
enum OffScreenBar {
    private static var keepers: [ObjectIdentifier: Timer] = [:]

    static func install(in appState: AppState) throws -> ThawBarPanel {
        let panel = ThawBarPanel()
        panel.performSetup(
            with: appState,
            displayInvalidations: Empty<Void, Never>(completeImmediately: false),
            displaySettlements: Empty<EnvironmentChange, Never>(completeImmediately: false)
        )
        panel.dismissesOnOutsideClick = false
        panel.showing.environment.makeKey = { _ in }
        // Off every screen the window has no display of its own; the show's checks read the one it was placed for.
        let display = NSScreen.main?.displayID
        panel.showing.environment.windowDisplay = { _ in display }
        panel.showing.environment.present = { panel, remainsCurrent in
            guard remainsCurrent() else { return }
            keepers[ObjectIdentifier(panel)]?.invalidate()
            keepers[ObjectIdentifier(panel)] = SettingsURIApprovalAlert.keepOffScreen(panel)
            panel.orderFrontRegardless()
        }
        appState.menuBarManager.thawBarPanelIfCreated = panel
        return panel
    }

    static func remove(_ panel: ThawBarPanel) {
        panel.close()
        keepers.removeValue(forKey: ObjectIdentifier(panel))?.invalidate()
    }
}
