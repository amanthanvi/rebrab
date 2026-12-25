//
//  ZenDeputyStandDownTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-REV-016b: during Zen Mode no Menu Bar Access dialog comes up for any route, an external press opens only an item
/// on show, and what Zen's end reveals waits for a drag whatever produces it.
@MainActor
@Suite("Zen Mode stands the menu bar deputy down", .serialized, .scratchDefaults)
struct ZenDeputyStandDownTests {
    /// The sections hold their app state weakly: the test keeps each one alive.
    @MainActor
    final class Keep {
        var states: [AppState] = []
    }

    private let keep = Keep()

    /// An app state whose sections run against a recording controller; hidden names the sections that are hidden.
    private func make(hidden: Set<MenuBarSectionName> = Set(MenuBarSectionName.allCases)) -> (AppState, RecordingSectionController) {
        let appState = AppState()
        keep.states.append(appState)
        let controller = RecordingSectionController()
        controller.hiddenSections = hidden
        appState.menuBarManager.sectionController = controller
        appState.menuBarManager.appState = appState
        for section in appState.menuBarManager.sections {
            section.attachForTesting(appState)
        }
        return (appState, controller)
    }

    /// Runs body with an inline reveal known to fit, and the Rebrab Bar observed rather than drawn.
    private func inline<T>(_ body: () throws -> T) rethrows -> T {
        let capacity = RevealCapacity(available: 4000, answer: .inactive, nativeOverflow: false)
        return try MenuBarSection.$capacityForTesting.withValue(capacity) {
            try MenuBarSection.$rebrabBarForTesting.withValue({ _ in /* Not drawn. */ }) {
                try body()
            }
        }
    }

    private static func item(_ title: String, window: CGWindowID) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.zen"), title: title, instanceIndex: 0),
            windowID: window,
            ownerPID: 999_971,
            sourcePID: 999_971,
            bounds: CGRect(x: 1000, y: 0, width: 24, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    /// One item in Hidden and one on show, as the section controller places them.
    private func items(_ appState: AppState, _ controller: RecordingSectionController) -> (hidden: String, shown: String) {
        let hidden = Self.item("Hidden", window: 711), shown = Self.item("Shown", window: 712)
        appState.itemManager.itemCache[.hidden] = [hidden]
        appState.itemManager.itemCache[.visible] = [shown]
        controller.itemSections[hidden.uniqueIdentifier] = .hidden
        controller.itemSections[shown.uniqueIdentifier] = .visible
        return (hidden.uniqueIdentifier, shown.uniqueIdentifier)
    }

    // MARK: A, no Menu Bar Access dialog during Zen

    private static let own = "com.amanthanvi.rebrab"

    private static func query(identifier: String? = nil, callback: String? = nil) -> SettingsURILauncherQuery {
        SettingsURILauncherQuery(identifier: identifier, callback: callback, broadcast: false, requestId: nil, move: nil)
    }

    private static let routes = [
        SettingsURIRequest(route: .launcher(.activateItem, query(identifier: "com.example.x:Item-0"))),
        SettingsURIRequest(route: .launcher(.listItems, query(callback: "launcher://list"))),
        SettingsURIRequest(route: .proxyPress(bundle: "com.example.x")),
        SettingsURIRequest(route: .dumpItems(callback: nil)),
    ]

    /// Counts the Menu Bar Access dialogs that came up.
    @MainActor
    final class Asks {
        var count = 0
    }

    private func admit(
        _ request: SettingsURIRequest, _ who: SettingsURISender, _ grants: SettingsURIDeputyGrants, zen: Bool, builtIn: Bool = false,
        asks: Asks
    ) -> SettingsURIHandler.Admission {
        SettingsURIHandler.admit(
            request, identity: who, builtInTrust: { _ in builtIn }, ownBundleID: Self.own, isZenModeActive: { zen },
            prompt: { _ in Issue.record("the settings dialog is not this route's"); return false },
            deputyGrants: grants, askDeputy: { _, _ in asks.count += 1; return true }
        )
    }

    private static func isZenStop(_ admission: SettingsURIHandler.Admission) -> Bool {
        if case let .stop(reason, code) = admission { return reason == SettingsURIHandler.zenRefusal && code == .zenActive }
        return false
    }

    @Test("During Zen an ungranted sender is refused on every Menu Bar Access route before any dialog")
    func zenAsksNothing() {
        let grants = SettingsURIDeputyGrants()
        let who = SettingsURIApprovalGateTests.sender("com.example.launcher", team: nil, hash: "aa")
        let asks = Asks()
        for request in Self.routes {
            let admission = admit(request, who, grants, zen: true, asks: asks)
            #expect(Self.isZenStop(admission), "\(request.route)")
        }
        #expect(asks.count == 0, "no dialog comes up")
        #expect(grants.count == 0)
        // Positive control: outside Zen the same sender is asked.
        #expect(admit(Self.routes[0], who, grants, zen: false, asks: asks) == .run)
        #expect(asks.count == 1)
    }

    @Test("During Zen a kept grant and a built-in sender go on, with no dialog")
    func zenKeepsGrantedReads() {
        let grants = SettingsURIDeputyGrants()
        let who = SettingsURIApprovalGateTests.sender("com.example.launcher", team: nil, hash: "aa")
        let asks = Asks()
        let list = Self.routes[1]
        #expect(admit(list, who, grants, zen: false, asks: asks) == .run, "the read is allowed and kept")
        #expect(asks.count == 1)
        #expect(admit(list, who, grants, zen: true, asks: asks) == .run, "the kept read runs during Zen")
        #expect(admit(Self.routes[0], who, grants, zen: true, asks: asks) != .run, "a press it holds no yes for is refused")
        let triggers = SettingsURIApprovalGateTests.sender("\(Self.own).module.triggers", team: "TEAMA00001", hash: nil)
        for request in Self.routes {
            #expect(admit(request, triggers, grants, zen: true, builtIn: true, asks: asks) == .run, "\(request.route)")
        }
        #expect(asks.count == 1, "nothing more was asked")
        #expect(admit(Self.routes[0], who, grants, zen: false, asks: asks) == .run, "the press is allowed and kept")
        #expect(admit(Self.routes[0], who, grants, zen: true, asks: asks) == .run, "the kept press goes on to the press checks")
        #expect(asks.count == 2)
    }

    @Test("During Zen the intents' deputy refuses before its dialog, and a kept read still runs")
    func intentAsksNothing() {
        let grants = SettingsURIDeputyGrants()
        var asked = 0
        let refused = IntentDeputy.admit(.read, grants: grants, session: .open, isZenModeActive: { true }) { asked += 1; return true }
        #expect(Self.isZenStop(refused))
        #expect(asked == 0)
        grants.giveIntents(.read)
        let kept = IntentDeputy.admit(.read, grants: grants, session: .open, isZenModeActive: { true }) { asked += 1; return true }
        #expect(kept == .run)
        #expect(asked == 0)
        // Positive control: outside Zen, with no kept read, it asks.
        let fresh = SettingsURIDeputyGrants()
        _ = IntentDeputy.admit(.read, grants: fresh, session: .open, isZenModeActive: { false }) { asked += 1; return false }
        #expect(asked == 1)
    }

    @Test("List Menu Bar Items says Zen Mode is on, not Allow at the Mac, and raises no dialog")
    func listIntentSaysZen() throws {
        let (appState, controller) = make()
        _ = items(appState, controller)
        appState.menuBarManager.activateZenMode()
        defer { appState.menuBarManager.deactivateZenMode(dragging: false) }
        let grants = SettingsURIDeputyGrants()
        var asked = 0
        try ThawIntentError.$trustOverride.withValue(true) {
            try withIntentAppStateNow(appState) {
                #expect(throws: ThawIntentError.zenModeIsOn) {
                    _ = try ListMenuBarItemsIntent.list(only: nil, grants: grants, session: .open) { asked += 1; return true }
                }
                grants.giveIntents(.read)
                _ = try ListMenuBarItemsIntent.list(only: nil, grants: grants, session: .open) { asked += 1; return true }
            }
        }
        #expect(asked == 0)
    }

    // MARK: B, the press seams

    /// Whether a press was authorized.
    private func some<T>(_ value: T?) -> Bool {
        value != nil
    }

    @Test("During Zen an external press of an item not on show gets no authorization; interactive and on-show presses do")
    func zenRefusesExternalHiddenPress() async {
        let (appState, controller) = make()
        let ids = items(appState, controller)
        let manager = appState.menuBarManager, gate = manager.revealGate
        #expect(some(await gate.admitItemPress(ids.hidden, origin: .request, isConcealed: true, trigger: .external)), "Zen off")
        manager.activateZenMode()
        defer { manager.deactivateZenMode(dragging: false) }
        #expect(!some(await gate.admitItemPress(ids.hidden, origin: .request, isConcealed: true, trigger: .external)))
        #expect(some(await gate.admitItemPress(ids.shown, origin: .request, isConcealed: false, trigger: .external)), "on show")
        #expect(some(await gate.admitItemPress(ids.hidden, origin: .request, isConcealed: true)), "the hotkey's press keeps its rule")
    }

    @Test("During Zen proxy-press makes no press by process")
    func zenRefusesProcessOnly() {
        let (appState, _) = make()
        let manager = appState.menuBarManager, gate = manager.revealGate
        #expect(some(gate.processOnlyAuthorization(bundle: "com.example.zen", deputy: nil)), "Zen off")
        manager.activateZenMode()
        defer { manager.deactivateZenMode(dragging: false) }
        #expect(!some(gate.processOnlyAuthorization(bundle: "com.example.zen", deputy: nil)))
    }

    @Test("proxy-press during Zen with no lock: one candidate not on show isn't pressed, one on show is, by identifier")
    func zenProxyPress() async {
        let (appState, controller) = make()
        let ids = items(appState, controller)
        let manager = appState.menuBarManager, gate = manager.revealGate
        var pressed: [String?] = []
        #expect(await AppDelegate.proxyPress(candidates: [ids.hidden], bundle: "com.example.zen", gate: gate) { pressed.append($0); return true })
        #expect(pressed == [nil], "Zen off: the press by process, as before")
        pressed = []
        manager.activateZenMode()
        defer { manager.deactivateZenMode(dragging: false) }
        #expect(!(await AppDelegate.proxyPress(candidates: [ids.hidden], bundle: "com.example.zen", gate: gate) { pressed.append($0); return true }))
        #expect(!(await AppDelegate.proxyPress(candidates: [ids.hidden, ids.shown], bundle: "com.example.zen", gate: gate) { pressed.append($0); return true }))
        #expect(pressed.isEmpty)
        #expect(await AppDelegate.proxyPress(candidates: [ids.shown], bundle: "com.example.zen", gate: gate) { pressed.append($0); return true })
        #expect(pressed == [ids.shown])
    }

    // MARK: Item 3, a drag a monitoring pause unwound

    @Test("Zen's held restore may run only with no drag on and the left button up")
    func heldRestoreMayRun() {
        #expect(HIDEventManager.heldRestoreMayRun(isDragging: false, pressedButtons: 0))
        #expect(HIDEventManager.heldRestoreMayRun(isDragging: false, pressedButtons: 2), "only the left button counts")
        #expect(!HIDEventManager.heldRestoreMayRun(isDragging: false, pressedButtons: 1))
        #expect(!HIDEventManager.heldRestoreMayRun(isDragging: false, pressedButtons: 3))
        #expect(!HIDEventManager.heldRestoreMayRun(isDragging: true, pressedButtons: 0))
    }

    /// A manager on fake monitors whose drag ends Zen mid-way, then is paused: Zen's end restore is held.
    private func pausedMidDrag(now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) -> (HIDEventManager, MenuBarManager, RecordingSectionController) {
        let (appState, controller) = make(hidden: [.alwaysHidden])
        let settings = AppSettings()
        settings.visibility.showOnHover = false
        settings.visibility.showMenuBarTooltips = false
        let hid = HIDEventManager(configuration: settings, factory: { _, _ in QuietMonitor() }, now: now)
        hid.appState = appState
        hid.startAll()
        let manager = appState.menuBarManager
        manager.activateZenMode()
        controller.hiddenSections = Set(MenuBarSectionName.allCases)
        hid.isDraggingMenuBarItem = true
        manager.deactivateZenMode(dragging: true)
        hid.stopAll()
        return (hid, manager, controller)
    }

    @Test("Monitoring resumes with the button up: the restore the unwound drag held runs, once")
    func resumeRunsTheHeldRestore() {
        let (hid, manager, controller) = pausedMidDrag()
        #expect(!hid.isDraggingMenuBarItem, "the pause unwound the drag")
        #expect(controller.shownSections.isEmpty, "nothing reveals before the resume")
        HIDEventManager.$pressedButtonsOverride.withValue(0) { inline { hid.startAll() } }
        #expect(controller.shownSections == [.hidden])
        #expect(!manager.automaticRevealsHeldForZen)
    }

    @Test("Monitoring resumes with the button still down: the restore waits for the release")
    func resumeKeepsAHeldButton() {
        let (hid, manager, controller) = pausedMidDrag()
        HIDEventManager.$pressedButtonsOverride.withValue(1) { inline { hid.startAll() } }
        #expect(controller.shownSections.isEmpty)
        #expect(manager.automaticRevealsHeldForZen)
        // The release the mouse-up monitor sees.
        inline { hid.handleMenuBarItemDragStop() }
        #expect(controller.shownSections == [.hidden])
        #expect(!manager.automaticRevealsHeldForZen)
    }

    @Test("The health check's forced recovery runs the held restore too")
    func healthRecoveryRunsTheHeldRestore() {
        var now = ContinuousClock.now
        let (hid, _, controller) = pausedMidDrag(now: { now })
        hid.stopAll()
        now = now.advanced(by: .seconds(11))
        HIDEventManager.$pressedButtonsOverride.withValue(0) { inline { hid.checkMonitorHealth() } }
        #expect(controller.shownSections == [.hidden])
    }

    // MARK: Item 4, every automatic reveal waits for the drop

    @Test("While Zen's end waits for a drag, both holds show nothing; the drop shows each once")
    func holdsWaitForTheDrop() {
        let heldDidChange = HeldSectionReveals.heldDidChange
        HeldSectionReveals.heldDidChange = {}
        defer { HeldSectionReveals.heldDidChange = heldDidChange }
        let (appState, controller) = make(hidden: [.alwaysHidden])
        let manager = appState.menuBarManager
        manager.activateZenMode()
        controller.hiddenSections = Set(MenuBarSectionName.allCases)
        manager.deactivateZenMode(dragging: true)
        #expect(!manager.isZenModeActive && manager.automaticRevealsHeldForZen)

        var itemsShown: [String] = []
        let itemHolds = HeldItemReveals.make(for: manager, reveal: { itemsShown.append($0) }, conceal: { _ in })
        var sectionShown = 0
        let sectionHolds = HeldSectionReveals.make(for: manager) { _, _ in sectionShown += 1 }
        itemHolds.hold("com.example.zen:a", for: "triggers")
        sectionHolds.hold(for: "triggers")
        #expect(itemsShown.isEmpty, "no item is shown under the drag")
        #expect(sectionShown == 0, "the section isn't shown under the drag")

        inline { manager.finishZenRestoreIfPending() }
        #expect(!manager.automaticRevealsHeldForZen)
        #expect(controller.shownSections == [.hidden], "the pre-Zen section, once, at the drop")
        itemHolds.resumeReveals()
        #expect(HeldSectionReveals.revealAgainIfHeld(.hidden, holds: sectionHolds))
        #expect(itemsShown == ["com.example.zen:a"])
        #expect(sectionShown == 1)
    }

    @Test("The hold-off is Zen on, or Zen's end waiting for a drag")
    func predicate() {
        let (appState, _) = make()
        let manager = appState.menuBarManager
        #expect(!manager.automaticRevealsHeldForZen)
        manager.activateZenMode()
        #expect(manager.automaticRevealsHeldForZen)
        manager.deactivateZenMode(dragging: true)
        #expect(manager.automaticRevealsHeldForZen, "Zen is off but its end waits for the drop")
        inline { manager.finishZenRestoreIfPending() }
        #expect(!manager.automaticRevealsHeldForZen)
    }

    // MARK: Wiring, pinned in the source

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test("Always Show and both holds read the hold-off, and only +Zen reads the drag wait")
    func producersReadTheHoldOff() throws {
        func source(_ path: String) throws -> String {
            try String(contentsOf: Self.root.appending(path: path), encoding: .utf8)
        }
        #expect(try source("Thaw/MenuBar/MenuBarManager.swift").contains("standsDownForZen: { [weak self] in self?.automaticRevealsHeldForZen == true }"))
        for path in ["Thaw/Modules/HeldItemReveals.swift", "Thaw/Modules/HeldSectionReveals.swift"] {
            #expect(try source(path).contains("isSuppressed: { [weak manager] in manager?.automaticRevealsHeldForZen == true }"), "\(path)")
        }
        let thaw = Self.root.appending(path: "Thaw")
        let enumerator = try #require(FileManager.default.enumerator(at: thaw, includingPropertiesForKeys: nil))
        var readers: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let name = url.lastPathComponent
            guard name != "MenuBarManager+Zen.swift", name != "MenuBarManager.swift" else { continue }
            if try String(contentsOf: url, encoding: .utf8).contains("zenRestoreWaitsForDrag") { readers.append(name) }
        }
        #expect(readers.isEmpty, "the drag wait is read outside +Zen: \(readers)")
    }
}

/// A monitor that never installs anything.
@MainActor
private final class QuietMonitor: EventMonitorProtocol {
    private(set) var isRunning = false
    func start() { isRunning = true }
    func stop() { isRunning = false }
    func ensureRunning() -> Bool {
        isRunning = true
        return true
    }
}

extension SettingsURIResponseSuites {
    /// MB-REV-016b: `activate-item` from a granted or built-in sender opens, during Zen, only an item on show.
    @MainActor
    @Suite("Launcher activate-item during Zen")
    struct LauncherActivateZenTests {
        private func send(_ fake: FakeLauncherEnvironment, zenRefuses: @escaping (String) -> Bool, huds: @escaping () -> Void) async throws -> URIDeliveryCapture {
            var environment = fake.environment
            environment.zenRefuses = zenRefuses
            environment.showZenRefusal = huds
            let url = try #require(URL(string: "rebrab://activate-item?item-id=com.example.app:Item&callback=floe://thaw-response"))
            let request = try #require(LauncherURIRequest(url: url))
            let capture = URIDeliveryCapture()
            await capture.run {
                await SettingsURIHandler.handleLauncherRequest(
                    request, sender: URIDeliveryCapture.testSender, environment: environment
                )
            }
            return capture
        }

        @Test("During Zen an item not on show isn't activated: the reply is zenModeOn, with one HUD")
        func zenRefusesActivation() async throws {
            let fake = FakeLauncherEnvironment()
            var huds = 0
            let capture = try await send(fake, zenRefuses: { _ in true }, huds: { huds += 1 })
            #expect(fake.activatedIdentifiers.isEmpty)
            #expect(huds == 1)
            let response = try capture.callbackResponse()
            #expect(response["status"] as? String == "error")
            #expect(response["error"] as? String == "zenModeOn")
            #expect(response["details"] as? String == "Zen Mode is on")
            let data = try #require(response["data"] as? [String: Any])
            #expect(data["outcome"] as? String == "zenModeOn")
        }

        @Test("An item on show activates during Zen, with no HUD")
        func shownItemActivates() async throws {
            let fake = FakeLauncherEnvironment()
            var huds = 0
            let capture = try await send(fake, zenRefuses: { _ in false }, huds: { huds += 1 })
            #expect(fake.activatedIdentifiers == ["com.example.app:Item"])
            #expect(huds == 0)
            #expect(try capture.callbackResponse()["status"] as? String == "success")
        }

        @Test("A press that failed because Zen started during its waits says zenModeOn")
        func failedPressAfterZenStarted() async throws {
            let fake = FakeLauncherEnvironment()
            fake.activationOutcome = .activationFailed
            var reads = 0, huds = 0
            // Not refused when asked first; refused once the press has run.
            let capture = try await send(fake, zenRefuses: { _ in reads += 1; return reads > 1 }, huds: { huds += 1 })
            #expect(fake.activatedIdentifiers == ["com.example.app:Item"])
            #expect(huds == 1)
            #expect(try capture.callbackResponse()["error"] as? String == "zenModeOn")
        }
    }
}
