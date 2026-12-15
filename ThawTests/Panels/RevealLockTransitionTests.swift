//
//  RevealLockTransitionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, council round 3, finding 7: one owner for each presentation transition, so a grant ends with the
/// presentation it was for and a reveal replacing one keeps what it passed with. These draw a Rebrab Bar panel, as
/// ThawBarPresentationTests does, and make no status items; run them with that suite.
/// Ten minutes: a time limit counts the wait at the scratch store's gate, which a full run makes minutes long.
@MainActor
@Suite("Reveal lock transitions", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct RevealLockTransitionTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let appState = AppState()
    private let controller = RecordingSectionController()
    private let gate: RevealGate
    private let panel: ThawBarPanel

    init() throws {
        gate = RevealLockFixture.gate(script, clock, try RevealLockFixture.defaults(), locking: [.hidden, .alwaysHidden])
        appState.menuBarManager.sectionController = controller
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        panel = ThawBarPanel()
        appState.menuBarManager.thawBarPanelIfCreated = panel
        panel.showing.environment.readSpace = { _ in 1 }
        // The real placement, with the entrance's fade-in and the keys taken out: the panel is treated as it is ordered, and
        // nothing asks for the keys (WindowTripwire).
        panel.showing.environment.present = { panel, remainsCurrent in
            guard remainsCurrent() else { return }
            OffDesktop.treat(panel)
            panel.orderFrontRegardless()
        }
        panel.showing.environment.makeKey = { _ in }
        panel.performSetup(
            with: appState,
            displayInvalidations: Empty<Void, Never>(completeImmediately: false),
            displaySettlements: Empty<EnvironmentChange, Never>(completeImmediately: false),
            workspaceNotifications: NotificationCenter(),
            windowNotifications: NotificationCenter()
        )
        panel.dismissesOnOutsideClick = false
    }

    private func section(_ name: MenuBarSectionName) -> MenuBarSection {
        let section = MenuBarSection(name: name)
        section.appState = appState
        return section
    }

    private func finishRehideProbe(_ rehide: RehideWorld) async {
        // A failing assertion can leave a countdown queued. Let it reach the fake clock before canceling it.
        await rehide.settle()
        rehide.controller.hidden(.hidden)
        await rehide.finishWaits()
        // The controller drops canceled task handles, so keep the fixture alive through their final hop.
        await rehide.settle()
        #expect(rehide.sectionHides.isEmpty)
    }

    @Test("The Rebrab Bar handing over to an inline reveal keeps the grants the reveal passed with")
    func barToInline() async throws {
        let screen = try #require(NSScreen.main)
        defer { panel.close() }
        #expect(await gate.unlocking([.hidden, .alwaysHidden], origin: .request))
        panel.show(section: .alwaysHidden, on: screen)
        section(.hidden).show(forcingInline: true, origin: .request)
        #expect(controller.shownSections == [.hidden])
        #expect(!gate.isLocked(.hidden), "the close kept the grant the inline reveal needs")
        #expect(gate.isLocked(.alwaysHidden), "and ended the one the inline reveal doesn't show")
        #expect(script.asked == 1)
    }

    @Test("A folder replacing a Hidden presentation ends its grant, and the Hidden hotkey then asks once and shows it")
    func folderThenHotkey() async throws {
        let screen = try #require(NSScreen.main)
        defer { panel.close() }
        #expect(await gate.unlocking([.hidden], origin: .request))
        panel.show(section: .hidden, on: screen)
        #expect(panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: []))
        #expect(panel.isVisible && panel.presentation == .folder)
        #expect(gate.isLocked(.hidden), "a folder holds no grant")
        // Kept for the whole test: the reveal after the dialog runs on the section, held weakly, as the manager owns it.
        let hidden = section(.hidden)
        defer { withExtendedLifetime(hidden) { /* Held until the end. */ } }
        hidden.toggle(triggeredByHotkey: .section)
        // The hotkey shows Hidden inline, or in the Rebrab Bar where its items don't fit inline (as on a notched test host).
        let shownInBar = { panel.isVisible && panel.presentation == .section && panel.currentSection == .hidden }
        for _ in 0 ..< 60 where controller.shownSections.isEmpty && !shownInBar() {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(script.asked == 2, "one dialog for the hotkey")
        #expect(controller.shownSections == [.hidden] || controller.shownSections.isEmpty && shownInBar())
        #expect(!gate.isLocked(.hidden))
    }

    @Test("The pointer shortcut waits for unlock, keeps its placement on retry and relocks on close")
    func authenticatedPointerShortcut() async throws {
        defer { panel.close() }
        let manager = appState.menuBarManager
        let hidden = try #require(manager.section(withName: .hidden))
        hidden.attachForTesting(appState)
        appState.settings.displaySettings.globalConfiguration = .defaultConfiguration.withUseThawBar(false)
        appState.settings.thawBar.thawBarLocationOnHotkey = false
        script.outcomes = [.dismissed, .granted]
        func press() async -> Bool {
            await withCheckedContinuation { continuation in
                HotkeyAction.toggleThawBarAtPointer.performToggleHiddenSection(appState: appState) { continuation.resume(returning: $0) }
            }
        }
        #expect(await !press())
        #expect(script.asked == 1 && gate.isLocked(.hidden))
        #expect(hidden.isHidden && !panel.isVisible && controller.shownSections.isEmpty)

        #expect(await press())
        #expect(script.asked == 2 && !gate.isLocked(.hidden))
        #expect(panel.isVisible && panel.currentSection == .hidden && panel.keyboardFocus.isActive)
        #expect(!manager.showOnHoverAllowed && controller.shownSections.isEmpty)
        HotkeyAction.toggleThawBarAtPointer.perform(appState: appState)
        #expect(hidden.isHidden && gate.isLocked(.hidden) && !panel.isVisible)
    }

    @Test("A folder replacing the section ends its rehide countdown and pointer monitor")
    func folderReplacementStopsSectionRehide() async throws {
        let screen = try #require(NSScreen.main)
        let rehide = RehideWorld()
        rehide.settings.strategy = .timed
        appState.menuBarManager.installRehideControllerForTesting(rehide.controller)
        defer { withExtendedLifetime(rehide) { panel.close() } }

        #expect(await gate.unlocking([.hidden], origin: .request))
        #expect(panel.show(section: .hidden, on: screen))
        rehide.controller.revealed(.hidden)
        #expect(rehide.controller.hasSectionCountdown(.hidden))
        #expect(rehide.moveHandlers[.hidden] != nil)
        await rehide.settle()
        #expect(rehide.sleeps.count == 1, "The section countdown should be waiting on the fixture clock.")

        #expect(panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: []))
        #expect(gate.isLocked(.hidden))
        #expect(!rehide.controller.hasSectionCountdown(.hidden), "The folder must cancel the section countdown.")
        #expect(rehide.moveHandlers[.hidden] == nil, "The folder must remove the section pointer monitor.")
        await finishRehideProbe(rehide)
    }

    @Test("A folder replacing an unlocked section inside its frame write ends the section grant")
    func folderReplacingDuringPlacementEndsGrant() async throws {
        let screen = try #require(NSScreen.main)
        defer { panel.close() }
        #expect(await gate.unlocking([.hidden], origin: .request))
        var openedFolder: Bool?
        panel.showing.environment.setFrame = { panel, frame in
            panel.setFrame(frame, display: true, animate: false)
            panel.showing.environment.setFrame = { $0.setFrame($1, display: true, animate: false) }
            #expect(!panel.isVisible && panel.currentSection == .hidden)
            openedFolder = panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: [])
        }

        #expect(!panel.show(section: .hidden, on: screen))
        #expect(openedFolder == true)
        #expect(panel.isVisible && panel.presentation == .folder)
        #expect(gate.isLocked(.hidden))
        #expect(gate.sectionGrants[.hidden] == nil)
    }

    @Test("An unknown Space on the Settings route revokes its Hidden grant and resets the icon")
    func settingsRefusalEndsGrant() async throws {
        let screen = try #require(NSScreen.main)
        defer { panel.close() }
        #expect(await gate.unlocking([.hidden], origin: .request))
        let manager = appState.menuBarManager
        let visible = try #require(manager.section(withName: .visible))
        visible.desiredState = .showSection
        panel.showing.environment.readSpace = { _ in nil }
        panel.showing.environment.usesSeparateSpaces = { true }

        ThawBarSettingsLink.showsBar(of: appState)(.hidden, screen.displayID)

        #expect(gate.isLocked(.hidden))
        #expect(gate.sectionGrants[.hidden] == nil)
        #expect(visible.desiredState == .hideSection)
        #expect(!panel.isVisible)
    }

    @Test("Refusing one section's opening preserves the other section's rehide")
    func refusalPreservesOtherSectionRehide() async throws {
        let screen = try #require(NSScreen.main)
        let rehide = RehideWorld()
        rehide.settings.strategy = .timed
        appState.menuBarManager.installRehideControllerForTesting(rehide.controller)
        defer { withExtendedLifetime(rehide) { panel.close() } }
        gate.setLock(false, .hidden)
        controller.revealedSection = .hidden
        controller.hiddenSections.remove(.hidden)
        #expect(await gate.unlocking([.alwaysHidden], origin: .request))
        rehide.controller.revealed(.hidden)
        rehide.controller.revealed(.alwaysHidden)
        #expect(rehide.controller.hasSectionCountdown(.hidden))
        #expect(rehide.moveHandlers[.hidden] != nil)
        #expect(rehide.controller.hasSectionCountdown(.alwaysHidden))
        await rehide.settle()
        #expect(rehide.sleeps.count == 2, "Both countdowns should be waiting before the opening is refused.")
        panel.showing.environment.readSpace = { _ in nil }
        panel.showing.environment.usesSeparateSpaces = { true }

        #expect(!panel.show(section: .alwaysHidden, on: screen))

        #expect(gate.isLocked(.alwaysHidden))
        #expect(!rehide.controller.hasSectionCountdown(.alwaysHidden))
        #expect(rehide.moveHandlers[.alwaysHidden] == nil)
        #expect(rehide.controller.hasSectionCountdown(.hidden))
        #expect(rehide.moveHandlers[.hidden] != nil)
        await finishRehideProbe(rehide)
    }

    @Test("The section caller never schedules rehide when the Bar refuses the opening")
    func refusedBarDoesNotScheduleSectionRehide() async throws {
        let screen = try #require(NSScreen.main)
        let rehide = RehideWorld()
        rehide.settings.strategy = .timed
        appState.menuBarManager.installRehideControllerForTesting(rehide.controller)
        appState.settings.displaySettings.globalConfiguration = .defaultConfiguration.withUseThawBar(true)
        defer { withExtendedLifetime(rehide) { panel.close() } }
        #expect(await gate.unlocking([.hidden], origin: .request))
        panel.showing.environment.present = { panel, _ in panel.showing.environment.readSpace = { _ in nil } }
        panel.showing.environment.usesSeparateSpaces = { true }

        section(.hidden).show(on: screen, origin: .request)

        #expect(gate.isLocked(.hidden))
        #expect(!panel.isVisible)
        #expect(!panel.hasPresentationWork)
        #expect(rehide.monitorStarts.isEmpty)
        #expect(!rehide.controller.hasSectionCountdown(.hidden))
        await finishRehideProbe(rehide)
    }

    @Test("An authenticated hotkey refused by the Bar restores hover and revokes its grant")
    func refusedAuthenticatedHotkeyRestoresHover() async throws {
        let screen = try #require(NSScreen.main)
        defer { panel.close() }
        let manager = appState.menuBarManager
        let hidden = section(.hidden)
        manager.showOnHoverAllowed = false
        appState.settings.displaySettings.globalConfiguration = .defaultConfiguration.withUseThawBar(true)
        panel.showing.environment.usesSeparateSpaces = { true }
        var attemptedWithGrant = false
        var attempted = false
        panel.showing.environment.readSpace = { [gate] _ in
            attemptedWithGrant = !gate.isLocked(.hidden)
            attempted = true
            return nil
        }
        defer { panel.showing.environment.readSpace = { _ in 1 } }

        #expect(gate.isLocked(.hidden))
        hidden.show(triggeredByHotkey: .section, on: screen, origin: .request)
        for _ in 0 ..< 60 where !attempted {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(attemptedWithGrant)
        #expect(script.asked == 1)
        #expect(hidden.isHidden && gate.isLocked(.hidden))
        #expect(gate.sectionGrants[.hidden] == nil)
        #expect(manager.showOnHoverAllowed)
    }

    @Test("A folder opened and closed over an unlocked inline reveal leaves its grant alone")
    func folderOverInline() async throws {
        let screen = try #require(NSScreen.main)
        defer { panel.close() }
        #expect(await gate.unlocking([.hidden], origin: .request))
        section(.hidden).show(forcingInline: true, origin: .request)
        #expect(controller.shownSections == [.hidden])
        panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: [])
        panel.close()
        #expect(!gate.isLocked(.hidden), "neither the folder's opening nor its close revoked the inline reveal's grant")
        #expect(script.asked == 1)
    }
}
