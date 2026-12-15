//
//  ZenRestoreProvenanceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Testing
@testable import Thaw

/// B09, B10 and B11 (#416, r3 §4.2): Zen's end restores only reveals with independent proof, the holds come back from
/// the holders registered then, and an independent Hidden panel takes precedence over an inline hold.
@MainActor
@Suite("Zen's end restores from proof and live holders (B09, B10, B11)", .serialized, .scratchDefaults)
struct ZenRestoreProvenanceTests {
    private let holder = "com.example.holder"

    /// The held-Hidden world, with the items a module holds and Zen's state.
    private func world() -> (HeldHiddenWorld, HeldItemReveals, ItemLog) {
        let world = HeldHiddenWorld()
        let log = ItemLog()
        let items = HeldItemReveals(
            reveal: { log.shown.append($0) }, conceal: { log.hidden.append($0) },
            isSuppressed: { [unowned manager = world.manager] in manager.automaticRevealsHeldForZen }
        )
        items.makeCurrent()
        world.holds.makeCurrent()
        return (world, items, log)
    }

    @MainActor
    final class ItemLog {
        var shown: [String] = []
        var hidden: [String] = []
    }

    // MARK: B09

    @Test("A hold-only Hidden leaves no restore of its own; each way its last holder goes leaves nothing shown at Zen's end",
          arguments: ["sender", "quit", "module stop", "Remove", "Off", "Reset"])
    func holdOnlyRestoreReadsLiveHolders(release: String) throws {
        let (world, items, log) = world()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: holder)
        items.hold("\(holder):A", for: holder)
        let manager = world.manager
        manager.activateZenMode()
        #expect(manager.sectionsRevealedBeforeZenMode.isEmpty, "a hold-only Hidden adds no restore")
        world.publish(nil)

        let stores = PrivacyStores()
        try PrivacyStores.seed([holder])
        let registrations = PrivacyRegistrations(items: { items }, section: { world.holds }, spaces: { nil }, isBuiltIn: { _ in false })
        switch release {
        case "sender":
            world.holds.release(for: holder)
            items.release("\(holder):A", for: holder)
        case "quit", "module stop":
            AppDelegate.releaseHolds(for: holder, items: items, section: world.holds, spaces: SpaceReporter(hostBundleIdentifier: nil), nowPlaying: NowPlayingReporter.shared)
        case "Remove": _ = try stores.commit(.remove(bundleID: holder), context: stores.context(registrations: registrations))
        case "Off": _ = try stores.commit(.setSwitch(on: false), context: stores.context(registrations: registrations))
        default: try AppSettings().resetAllowedApps(approvals: stores.context(registrations: registrations))
        }

        let shownBefore = world.holdShows
        manager.deactivateZenMode(dragging: false)
        #expect(world.controller.shownSections.isEmpty, "\(release): no plain show")
        #expect(world.holdShows == shownBefore, "\(release): no hold left to show it")
        #expect(!log.shown.dropFirst().contains("\(holder):A"), "\(release): the ended item isn't resumed")
    }

    @Test("A surviving holder brings Hidden back through its hold at Zen's end")
    func survivingHolderRestores() {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: holder)
        world.manager.activateZenMode()
        world.publish(nil)
        world.manager.deactivateZenMode(dragging: false)
        #expect(world.holdShows == 2 && world.controller.shownSections.isEmpty, "through the hold, not a plain show")
    }

    @Test("During the drag's wait a hold's reveal stays down until the restore runs")
    func dragWindowStandsDown() {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        world.manager.activateZenMode()
        world.manager.deactivateZenMode(dragging: true)
        world.holds.hold(for: holder)
        #expect(world.holdShows == 0, "016b: nothing reaches the bar before the drop's restore")
        world.manager.finishZenRestoreIfPending()
        #expect(world.holdShows == 1)
    }

    // MARK: B10, B11

    @Test("A Hidden panel open before Zen comes back as that panel after the drag, with a surviving hold parked, not forced inline")
    func panelRestoresOverASurvivingHold() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.holds.hold(for: holder)
        #expect(world.holdShows == 0, "parked behind the panel")

        world.manager.activateZenMode()
        #expect(world.manager.zenRestore.records.map(\.kind) == [.panel])
        #expect(!panel.isVisible, "Zen's hide closed it")
        world.manager.deactivateZenMode(dragging: true)
        world.manager.activateZenMode()
        world.manager.deactivateZenMode(dragging: true)
        world.manager.finishZenRestoreIfPending()

        #expect(panel.isVisible && panel.presentation == .section && panel.currentSection == .hidden, "the same kind of reveal")
        #expect(world.holdShows == 0, "no forced inline while the panel is up")
        #expect(world.controller.shownSections.isEmpty)
    }

    @Test("A panel restore whose holder went during the drag's wait restores the panel and nothing for the hold")
    func panelRestoreAfterRemoveDuringWait() throws {
        let (world, items, _) = world()
        defer { HeldSectionReveals.current = nil }
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.holds.hold(for: holder)
        world.manager.activateZenMode()
        world.manager.deactivateZenMode(dragging: true)
        let stores = PrivacyStores()
        try PrivacyStores.seed([holder])
        let registrations = PrivacyRegistrations(items: { items }, section: { world.holds }, spaces: { nil }, isBuiltIn: { _ in false })
        _ = try stores.commit(.remove(bundleID: holder), context: stores.context(registrations: registrations))
        world.manager.finishZenRestoreIfPending()
        #expect(panel.isVisible && panel.currentSection == .hidden)
        #expect(world.holdShows == 0 && !world.holds.isHeld)
    }

    @Test("An Always Hidden panel open before Zen comes back as that panel, with a live Hidden holder kept parked, not forced inline")
    func alwaysHiddenPanelRestoresOverALiveHold() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .alwaysHidden, on: screen))
        world.holds.hold(for: holder)
        #expect(world.holdShows == 0, "parked behind the Always Hidden panel")

        world.manager.activateZenMode()
        #expect(world.manager.zenRestore.records.map(\.section) == [.alwaysHidden])
        #expect(world.manager.zenRestore.records.map(\.kind) == [.panel])
        world.manager.deactivateZenMode(dragging: false)
        #expect(panel.isVisible && panel.currentSection == .alwaysHidden, "the same panel")
        #expect(world.holdShows == 0 && world.controller.shownSections.isEmpty, "the hold stays parked, nothing inline")
        #expect(world.holds.isHeld)
    }

    @Test("A Hidden panel open before Zen comes back over a hold made during Zen, which stays parked")
    func panelRestoresOverAHoldMadeDuringZen() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.manager.activateZenMode()
        world.holds.hold(for: holder)
        #expect(world.holdShows == 0, "Zen keeps it back")
        world.manager.deactivateZenMode(dragging: false)
        #expect(panel.isVisible && panel.currentSection == .hidden)
        #expect(world.holdShows == 0 && world.controller.shownSections.isEmpty, "parked behind the restored panel")
        #expect(world.holds.isHeld)
    }

    @Test("An Always Hidden reveal before Zen restores Always Hidden only, with no Hidden of its own")
    func alwaysHiddenSuppliesNoHidden() {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        world.person(.alwaysHidden)
        world.manager.activateZenMode()
        #expect(world.manager.sectionsRevealedBeforeZenMode == [.alwaysHidden])
    }

    @Test("A restore made stale by a newer Zen, a hard lock or a new controller shows nothing and leaves holds alone")
    func staleRestoreShowsNothing() throws {
        for staleness in ["hard lock", "controller"] {
            let (world, _, _) = world()
            defer { HeldSectionReveals.current = nil }
            let panel = try OffScreenBar.install(in: world.appState)
            defer { OffScreenBar.remove(panel) }
            let screen = try #require(NSScreen.main)
            #expect(panel.show(section: .hidden, on: screen))
            world.manager.activateZenMode()
            world.manager.deactivateZenMode(dragging: true)
            switch staleness {
            case "hard lock": world.manager.revealGate.relockAndHide()
            default: world.manager.sectionController = RecordingSectionController()
            }
            world.manager.finishZenRestoreIfPending()
            #expect(!panel.isVisible, "\(staleness): nothing restored")
        }
    }

    @Test("An inline reveal from before Zen comes back, unless a hard lock or a new controller came during the drag's wait",
          arguments: ["none", "hard lock", "controller", "controller again"])
    func staleInlineRestoreShowsNothing(staleness: String) throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        // Any Rebrab Bar this reveal might choose stays off the screen (B-W).
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        world.person(.hidden)
        world.manager.activateZenMode()
        #expect(world.manager.zenRestore.records.map(\.kind) == [.inline])
        world.publish(nil)
        world.manager.deactivateZenMode(dragging: true)
        var controller = world.controller
        switch staleness {
        case "hard lock": world.manager.revealGate.relockAndHide()
        case "controller":
            // A new controller that still hides Hidden: only the record's own controller check refuses it.
            controller = RecordingSectionController()
            controller.hiddenSections = [.hidden, .alwaysHidden]
            world.manager.sectionController = controller
        case "controller again":
            // Another controller, then the first again: the stand-in for a later controller at a freed one's address (#480).
            world.manager.sectionController = RecordingSectionController()
            world.manager.sectionController = controller
        default: break
        }
        world.manager.finishZenRestoreIfPending()
        if staleness == "none" {
            #expect(controller.shownSections == [.hidden], "the control: a valid record shows Hidden again")
        } else {
            #expect(controller.shownSections.isEmpty && !panel.isVisible, "\(staleness): nothing restored")
        }
    }

    @Test("A Zen started during the drag's wait keeps the newer capture: Hidden opened in a panel meanwhile comes back as that panel (#480)")
    func newerCaptureWinsOverTheOwedRecord() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        world.person(.hidden)
        world.manager.activateZenMode()
        #expect(world.manager.zenRestore.records.map(\.kind) == [.inline])
        world.publish(nil)
        world.manager.deactivateZenMode(dragging: true)
        // During the drag's wait the person opens Hidden in the Rebrab Bar, and Zen starts again.
        #expect(panel.show(section: .hidden, on: screen))
        world.manager.activateZenMode()
        #expect(world.manager.zenRestore.records.map(\.kind) == [.panel], "the newer capture, not the owed inline record")
        world.manager.deactivateZenMode(dragging: false)
        #expect(panel.isVisible && panel.currentSection == .hidden, "back as the panel the person had open")
        #expect(world.controller.shownSections.isEmpty, "not inline")
    }

    @Test("A panel opened during the drag's wait comes back alone, whichever section the owed panel showed (R487 S1)",
          arguments: [MenuBarSection.Name.alwaysHidden, .hidden])
    func panelOpenedDuringTheWaitComesBackAlone(owed: MenuBarSection.Name) throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        let opened: MenuBarSection.Name = owed == .hidden ? .alwaysHidden : .hidden
        #expect(panel.show(section: owed, on: screen))
        world.manager.activateZenMode()
        #expect(world.manager.zenRestore.records.map(\.section) == [owed])
        world.manager.deactivateZenMode(dragging: true)
        // During the drag's wait the person opens the other section's panel, and Zen starts again.
        #expect(panel.show(section: opened, on: screen))
        world.manager.activateZenMode()
        #expect(world.manager.zenRestore.records.map(\.section) == [opened], "what is open now replaces the owed record")
        world.manager.deactivateZenMode(dragging: false)
        #expect(panel.isVisible && panel.currentSection == opened, "the panel opened during the wait, and nothing else")
        #expect(world.controller.shownSections.isEmpty)
    }

    @Test("With nothing opened during the drag's wait, the owed records come back when Zen starts again and ends (R487 S1)")
    func owedRecordsReturnWhenNothingOpened() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        // Any Rebrab Bar this reveal might choose stays off the screen (B-W).
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        world.person(.hidden)
        world.manager.activateZenMode()
        world.publish(nil)
        world.manager.deactivateZenMode(dragging: true)
        world.manager.activateZenMode()
        #expect(world.manager.zenRestore.records.map(\.kind) == [.inline], "still owed")
        world.manager.deactivateZenMode(dragging: false)
        #expect(world.controller.shownSections == [.hidden], "the owed inline reveal comes back")
    }

    @Test("A panel restore made stale as it orders front fails its own fence there, though the Bar's binding is still current")
    func restoreStaleAtOrderFrontFailsItsFence() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.manager.activateZenMode()
        // The controller is replaced as the panel orders front: the restore is stale, the panel's binding isn't.
        let present = panel.showing.environment.present
        var orderedFront: Bool?
        panel.showing.environment.present = { [unowned manager = world.manager] panel, remainsCurrent in
            let fresh = RecordingSectionController()
            fresh.hiddenSections = [.hidden, .alwaysHidden]
            manager.sectionController = fresh
            orderedFront = remainsCurrent()
            present(panel, remainsCurrent)
        }
        world.manager.deactivateZenMode(dragging: false)
        panel.showing.environment.present = present
        // What the order-front is handed says the presentation is no longer current; this double then doesn't order it.
        // Production's entrance orders first and lets arm close it, behind the Bar's own guard just before (#427).
        #expect(orderedFront == false, "the restore's fence answers at the order-front")
        #expect(!panel.isVisible, "the restore's own fence refuses it")
    }

    @Test("A restore superseded while the panel is installed shows nothing, and the Bar's own fence still refuses a stale show")
    func supersededCompletionInstallsNothing() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.holds.hold(for: holder)
        world.manager.activateZenMode()
        // Zen starts again from inside the panel's order-front: the restore that was installing it is stale.
        let present = panel.showing.environment.present
        panel.showing.environment.present = { [unowned manager = world.manager] panel, remainsCurrent in
            manager.activateZenMode()
            present(panel, remainsCurrent)
        }
        world.manager.deactivateZenMode(dragging: false)
        panel.showing.environment.present = present
        #expect(!panel.isVisible, "a stale completion installs no panel")
        #expect(world.holdShows == 0, "nor lets the hold in")

        // The Zen that started inside the order-front ends: the half-installed panel left no inline Hidden to restore, and
        // the live hold comes back through its own gate.
        world.manager.deactivateZenMode(dragging: false)
        #expect(world.controller.shownSections.isEmpty, "no inline restore from the stale completion")
        #expect(world.holdShows == 1)

        // #427's own fence, with no restore: a show replaced while it orders front refuses the older presentation.
        panel.close()
        var replaced = false
        panel.showing.environment.present = { panel, remainsCurrent in
            if !replaced {
                replaced = true
                _ = panel.showing.begin(on: screen)
            }
            present(panel, remainsCurrent)
        }
        #expect(!panel.show(section: .hidden, on: screen), "the replaced show is refused")
        panel.showing.environment.present = present
    }

    @Test("A restore found stale as it arms closes only its panel: an independent Always Hidden grant survives")
    func staleAtArmKeepsOtherGrants() async throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        world.manager.revealGate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.alwaysHidden])
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.manager.activateZenMode()
        world.manager.deactivateZenMode(dragging: true)
        // The person unlocks Always Hidden while the drop is awaited: a grant of its own, independent of the restore.
        #expect(await world.manager.revealGate.unlock([.alwaysHidden]))
        // The restore orders its panel front, then goes stale before it arms.
        let present = panel.showing.environment.present
        panel.showing.environment.present = { [unowned manager = world.manager] panel, remainsCurrent in
            present(panel, remainsCurrent)
            let fresh = RecordingSectionController()
            fresh.hiddenSections = [.hidden, .alwaysHidden]
            manager.sectionController = fresh
        }
        world.manager.finishZenRestoreIfPending()
        panel.showing.environment.present = present
        #expect(!panel.isVisible, "the stale restore's panel is closed")
        #expect(!world.manager.revealGate.isLocked(.alwaysHidden), "and the independent grant survives")
    }

    @Test("A presentation begun inside a restore's show is fenced by its own binding, not by the restore")
    func innerPresentationIsntFencedByTheRestore() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.manager.activateZenMode()
        let present = panel.showing.environment.present
        var innerIsCurrent: Bool?
        panel.showing.environment.present = { [unowned manager = world.manager] panel, remainsCurrent in
            // A newer presentation begins, and the restore goes stale.
            let inner = panel.showing.begin(on: screen)
            let fresh = RecordingSectionController()
            fresh.hiddenSections = [.hidden, .alwaysHidden]
            manager.sectionController = fresh
            innerIsCurrent = inner.map { panel.showing.isCurrent($0.binding) }
            present(panel, remainsCurrent)
        }
        world.manager.deactivateZenMode(dragging: false)
        panel.showing.environment.present = present
        #expect(innerIsCurrent == true, "the stale restore fences only its own presentation")
        #expect(!panel.isVisible, "the restore's own show is refused")
    }

    @Test("A refused restore lets a live hold back in through its own gates")
    func refusedRestoreFallsBackToTheHold() throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.holds.hold(for: holder)
        world.manager.activateZenMode()
        // The display the panel was placed for is gone by the restore: the Bar refuses the show.
        panel.showing.environment.attachedScreen = { _ in nil }
        world.manager.deactivateZenMode(dragging: false)
        #expect(!panel.isVisible)
        #expect(world.holdShows == 1, "the hold came back on the bar")
    }

    @Test("A locked Hidden panel loses its grant to Zen's hide and isn't restored: Zen's end never asks")
    func lockedPanelIsNotRestored() async throws {
        let (world, _, _) = world()
        defer { HeldSectionReveals.current = nil }
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        world.manager.revealGate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.hidden])
        #expect(await world.manager.revealGate.unlock([.hidden]))
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.manager.activateZenMode()
        world.manager.deactivateZenMode(dragging: false)
        #expect(!panel.isVisible)
        #expect(script.asked == 1, "only the person's own unlock asked")
    }
}
