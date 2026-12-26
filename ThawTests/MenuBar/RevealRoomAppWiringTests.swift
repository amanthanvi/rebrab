//
//  RevealRoomAppWiringTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// RevealRoom where it meets the app (#132 round 1, items 4, 6, 8, 11-13): the real context's gates and drawn row, the
/// Rebrab Bar's and the holds' re-plans, the transitions, the setting, the testing scope and the drop.
@MainActor
@Suite("RevealRoom app wiring", .serialized, .scratchDefaults)
struct RevealRoomAppWiringTests {
    @Test("The real context reads the gates from a real attribution, the scroll cause, a hold and the settings")
    func realContextGates() {
        let previous = HeldSectionReveals.current
        HeldSectionReveals.current = nil
        defer { HeldSectionReveals.current = previous }
        let appState = AppState()
        let attribution = RevealAttribution()
        let context = AppSectionControlContext(appState: appState, revealAttribution: attribution)
        #expect(context.revealRoomGates(on: 1) == RevealRoomGates(), "nothing set: no gate")
        attribution.policy { #expect(context.revealRoomGates(on: 1).revealIsPolicy, "Rebrab's own reveal") }
        attribution.moduleHold { #expect(context.revealRoomGates(on: 1).revealIsModuleHold, "a module's hold") }
        RevealCause.$isScroll.withValue(true) { #expect(context.revealRoomGates(on: 1).revealIsScroll) }
        let holds = HeldSectionReveals(isRevealed: { true }, reveal: {}, conceal: {})
        holds.makeCurrent()
        let heldDidChange = HeldSectionReveals.heldDidChange
        HeldSectionReveals.heldDidChange = {}
        defer { HeldSectionReveals.heldDidChange = heldDidChange }
        holds.hold(for: "module")
        #expect(context.revealRoomGates(on: 1).hiddenHeld)
        appState.settings.layout.revealRoom = .leftOfIcon
        appState.settings.layout.enableNativeAppHiding = true
        let gates = context.revealRoomGates(on: 1)
        #expect(gates.setting == .leftOfIcon && gates.perAppChosen)
    }

    @Test("The real context's row is the item cache on the display, right of macOS's overflow button the bar observation saw")
    func realContextRow() async throws {
        let main = CGMainDisplayID()
        let display = CGDisplayBounds(main)
        let appState = AppState()
        let folded = RevealRoomWiringTests.item("com.f", "F", x: display.minX + 100)
        let drawn = RevealRoomWiringTests.item("com.d", "D", x: display.minX + 300)
        var cache = MenuBarItemCache(displayID: main)
        cache[.visible] = [folded, drawn]
        appState.itemManager.itemCache = cache
        let context = AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution())
        BarObservation.$shared.withValue(BarObservation()) {
            #expect(context.revealRoomRow(on: main).identifiers == [folded.canonicalIdentifier, drawn.canonicalIdentifier])
        }
        let observation = BarObservation()
        let button = DrawnItem(kind: .overflowIndicator, frame: CGRect(x: display.minX + 200, y: display.minY, width: 30, height: 24), ownerPID: 1, childIndex: 0)
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [button])
        observation.source = { { (snapshot, nil) } }
        await observation.refresh()
        BarObservation.$shared.withValue(observation) {
            #expect(context.revealRoomRow(on: main).identifiers == [drawn.canonicalIdentifier], "what is left of the button is folded")
        }
    }

    @Test("The Rebrab Bar coming on screen and going off re-plans, once each")
    func rebrabBarReplans() {
        var replans = 0
        let previous = ThawBarEntrance.visibilityDidChange
        ThawBarEntrance.visibilityDidChange = { replans += 1 }
        defer { ThawBarEntrance.visibilityDidChange = previous }
        let panel = NSPanel(contentRect: CGRect(x: -3000, y: -3000, width: 40, height: 20), styleMask: [.nonactivatingPanel], backing: .buffered, defer: true)
        // As the Rebrab Bar's own panel. By default AppKit fades a nonactivating panel out for about 0.25 s after it is ordered
        // out, and one ordered in and out in the same turn fades at the corner of the main display, wherever its frame is.
        panel.animationBehavior = .none
        ThawBarEntrance.present(panel, reduceMotion: true)
        #expect(replans == 1)
        ThawBarEntrance.present(panel, reduceMotion: true)
        #expect(replans == 1, "a reopen while visible isn't a change")
        ThawBarEntrance.dismiss(panel)
        #expect(replans == 2)
        ThawBarEntrance.dismiss(panel)
        #expect(replans == 2)
    }

    @Test("A module's first hold and the last release each re-plan; holds in between don't")
    func holdsReplan() {
        var replans = 0
        let previous = HeldSectionReveals.heldDidChange
        HeldSectionReveals.heldDidChange = { replans += 1 }
        defer { HeldSectionReveals.heldDidChange = previous }
        let holds = HeldSectionReveals(isRevealed: { true }, reveal: {}, conceal: {})
        holds.hold(for: "a")
        holds.hold(for: "b")
        #expect(replans == 1)
        holds.release(for: "a")
        #expect(replans == 1)
        holds.release(for: "b")
        #expect(replans == 2)
    }

    @Test("A display change and sleep end the reveal's room")
    func transitionsEndRoom() async throws {
        for name in ["display", "sleep"] {
            let context = RevealRoomWiringTests.Context()
            context.savedSectionOrder = ["visible": ["com.v1:V1"], "hidden": ["com.h:H"]]
            context.liveItems = [RevealRoomWiringTests.item("com.v1", "V1", x: 100), RevealRoomWiringTests.item("com.h", "H", x: 60)]
            context.gates.setting = .shown
            let suites = ScratchSuites(prefix: "RevealRoomAppWiringTests")
            let controller = try RebrabSectionController(
                context: context, hider: RevealRoomWiringTests.Hider(), defaults: #require(suites.make()), ownBundleIDs: []
            )
            let invalidations = PassthroughSubject<Void, Never>(), sleeps = PassthroughSubject<Void, Never>()
            let subscriptions = RevealRoomTransitions.ending(
                controller, invalidations: invalidations.eraseToAnyPublisher(), sleeps: sleeps.eraseToAnyPublisher()
            )
            controller.pendingReveal = (.request, 1, false)
            controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
            await controller.applyNow()
            #expect(!controller.appliedPlan.madeRoom.isEmpty, "\(name): room first")
            (name == "display" ? invalidations : sleeps).send(())
            await controller.applyNow()
            #expect(controller.appliedPlan.madeRoom.isEmpty, "\(name): room ends")
            _ = subscriptions
        }
    }

    @Test("An unknown stored setting reads as Off, and Reset Settings puts it back to Off")
    func settingReadsAndResets() {
        let layout = LayoutSettings()
        layout.revealRoom = .shown
        Defaults.store.set("someday", forKey: LayoutSettings.revealRoomKey)
        layout.loadInitialState()
        #expect(layout.revealRoom == .off)
        layout.revealRoom = .leftOfIcon
        #expect(Defaults.store.string(forKey: LayoutSettings.revealRoomKey) == "leftOfIcon")
        let appState = AppState()
        appState.settings.layout.revealRoom = .shown
        appState.settings.resetLayout()
        #expect(appState.settings.layout.revealRoom == .off)
    }

    @Test("Per-app chosen or in force makes the room unavailable, to the controller and the picker alike")
    func perAppRule() {
        #expect(!RevealRoomSetting.isUnavailable(perAppChosen: false, perAppInForce: false))
        #expect(RevealRoomSetting.isUnavailable(perAppChosen: true, perAppInForce: false))
        #expect(RevealRoomSetting.isUnavailable(perAppChosen: false, perAppInForce: true))
        let defaults = UserDefaults(suiteName: "RevealRoomAppWiringTests-mode-\(UUID().uuidString)")
        defaults?.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        #expect(defaults.map { MenuBarMechanism.storedMode(in: $0) } == .perApp, "the picker reads the stored mode")
    }

    @Test("The testing scope narrows the room in force with what it hides")
    func scopedRoom() {
        var plan = HidingPlan()
        plan.hiddenApps = ["com.a", "com.b"]
        plan.concealedIdentifiers = ["com.a:A", "com.b:B"]
        plan.madeRoom = ["com.a:A", "com.b:B"]
        let scoped = TestingWriteScope.scoped(plan, scope: ["com.a"], executableName: { _ in nil })
        #expect(scoped.madeRoom == ["com.a:A"])
    }

    @MainActor
    final class Assessment: AssessmentControlling {
        var isActive = true
        private(set) var invalidations = 0

        func activate(allowedBundleIDs _: [String], systemItems _: [AssessmentSystemItem], timeout _: TimeInterval) async throws {
            isActive = true
        }

        func invalidate() {
            invalidations += 1
            isActive = false
        }
    }

    @Test("The mechanism's drop reaches Standard's stop, which drops the assertion")
    func dropReachesStop() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "RevealRoomAppWiringTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        let assessment = Assessment()
        let mechanism = MenuBarMechanism(testing: control, standard: StandardAllowListHider(assessment: assessment))
        mechanism.dropHiding()
        #expect(assessment.invalidations == 1)
    }

    @Test("Turning a lock on through the reveal gate ends the room, an Always Hidden lock during a Hidden reveal included")
    func lockTurnedOnEndsTheRoom() async throws {
        let appState = AppState()
        let context = RevealRoomWiringTests.Context()
        context.savedSectionOrder = ["visible": ["com.v1:V1"], "hidden": ["com.h:H"]]
        context.liveItems = [RevealRoomWiringTests.item("com.v1", "V1", x: 100), RevealRoomWiringTests.item("com.h", "H", x: 60)]
        context.gates.setting = .shown
        let suites = ScratchSuites(prefix: "RevealRoomAppWiringTests")
        let controller = try RebrabSectionController(
            context: context, hider: RevealRoomWiringTests.Hider(), defaults: #require(suites.make()), ownBundleIDs: []
        )
        appState.menuBarManager.sectionController = controller
        let gate = try RevealLockFixture.gate(RevealLockScript(), RevealLockClock(), RevealLockFixture.defaults(), locking: [])
        gate.attach(appState.menuBarManager)
        controller.pendingReveal = (.request, 1, false)
        controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
        await controller.applyNow()
        #expect(!controller.appliedPlan.madeRoom.isEmpty && !controller.currentPlan().madeRoom.isEmpty, "room first")
        let withRoom = controller.currentPlan()
        gate.setLock(true, .alwaysHidden)
        await controller.applyNow()
        #expect(controller.revealedSection == .hidden, "an Always Hidden lock doesn't close a Hidden reveal")
        #expect(controller.revealOrigin == .lapsed && controller.appliedPlan.madeRoom.isEmpty, "but it ends the room")
        #expect(controller.currentPlan().madeRoom.isEmpty, "and the next plan makes none")
        #expect(withRoom.hiddenApps.isSuperset(of: controller.currentPlan().hiddenApps), "room only ever added hiding")
    }
}
