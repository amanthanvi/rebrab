//
//  UnderTheNotchSuiteTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import NotchCore
import NotchCoreUI
import NotchIsland
import SwiftUI
import Testing
@testable import Thaw

/// A module with a page, so the tray has one before NS-SURF-019's.
@MainActor
private final class OnePageModule: NotchModule {
    static let moduleID: ModuleID = "onepage"
    let id: ModuleID = "onepage"

    var trayPage: NotchTrayPage? {
        NotchTrayPage(id: id, title: "One", systemImage: "circle") { AnyView(EmptyView()) }
    }

    func start(context _: NotchModuleContext) throws {}
    func stop() {}
}

/// NS-SURF-019's page in the running suite (plan §6, §9): its place after the modules' pages, only on the main
/// display's notch, the switch closing its tray, its safe-mode marker, and the real view's one read per open.
@MainActor
@Suite(.serialized, .scratchDefaults, .enabled(if: NSScreen.screens.first != nil), .timeLimit(.minutes(1)))
struct UnderTheNotchSuiteTests {
    @MainActor
    final class Count {
        var value = 0
    }

    private let suiteName = "UnderTheNotchSuiteTests.\(UUID().uuidString)"
    private static let main: CGDirectDisplayID = 1
    private static let markerKey = NotchSafeMode.callMarkerKey(SafeModeLedger.shell, NotchSuiteController.underTheNotchMarkerName)

    private var store: UserDefaults {
        UserDefaults(suiteName: suiteName)!
    }

    /// Far off every display, so the windows the suite makes never draw where anyone sees them.
    private static let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)

    private static func notch(_ displayID: CGDirectDisplayID) -> IslandScreen {
        let metrics = NotchScreenMetrics(screenFrame: frame, notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32))
        return IslandScreen(displayID: displayID, screen: NSScreen.screens[0], metrics: metrics, barHeight: 38)
    }

    private static func capsule(_ displayID: CGDirectDisplayID) -> IslandScreen? {
        IslandScreen.capsule(displayID: displayID, screen: NSScreen.screens[0], room: frame.minX + 600 ... frame.minX + 1100, barHeight: 24, screenFrame: frame)
    }

    private static let entry = NotchModuleEntry(
        type: OnePageModule.self, name: "One", summary: "A module with a page", systemImage: "circle", hasLanded: true,
        make: { OnePageModule() }, id: "onepage"
    )

    private func launch(
        screens: [IslandScreen]? = nil,
        showsPage: Bool = true,
        safeMode: NotchSafeMode? = nil,
        appState: AppState = AppState(),
        asked: Count? = nil
    ) -> NotchSuiteController {
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        settings.enabledModules = ["onepage"]
        settings.showsUnderTheNotch = showsPage
        let screens = screens ?? [Self.notch(Self.main)]
        let controller = NotchSuiteController(
            settings: settings,
            safeMode: safeMode ?? NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [Self.entry],
            markerWait: { try? await Task.sleep(for: .seconds(3600)) },
            screens: { screens },
            usesSystemPermissions: false
        )
        controller.underTheNotch.mainDisplayID = { Self.main }
        controller.underTheNotch.displays = { [Self.main] }
        if let asked {
            controller.requestPermission = { _ in asked.value += 1; return false }
        }
        controller.performSetup(with: appState)
        return controller
    }

    private func cleanUp(_ controller: NotchSuiteController) {
        controller.prepareForTermination()
        store.removePersistentDomain(forName: suiteName)
    }

    private var isMarked: Bool {
        store.object(forKey: Self.markerKey) != nil
    }

    // MARK: Placement and where it's offered

    @Test("After the modules' pages: the tray opens on the module page, and the page is there to switch to")
    func placement() throws {
        let controller = launch()
        defer { cleanUp(controller) }
        #expect(controller.trayPages.map(\.id) == ["onepage", UnderTheNotchRules.pageID])
        let island = try #require(controller.island)
        island.toggleTray()
        #expect(island.openPage(on: Self.main) == "onepage", "the first page is the module's")
        island.closeTray()
        island.toggleTray(page: UnderTheNotchRules.pageID)
        #expect(island.openPage(on: Self.main) == UnderTheNotchRules.pageID, "the main display's notch offers it")
    }

    @Test("A Capsule unit's pages leave it out, and another display's notch does too")
    func notOnTheCapsuleOrAnotherDisplay() throws {
        let capsule = try #require(Self.capsule(Self.main))
        for screen in [capsule, Self.notch(2)] {
            let controller = launch(screens: [screen])
            defer { cleanUp(controller) }
            let island = try #require(controller.island)
            island.toggleTray(page: UnderTheNotchRules.pageID)
            #expect(island.openPage(on: screen.displayID) == "onepage", "falls back to the first page")
        }
    }

    @Test("Switched off, the page is gone; switched off with the main tray on it, that tray closes, the pointer elsewhere")
    func theSwitch() throws {
        let off = launch(showsPage: false)
        #expect(off.trayPages.map(\.id) == ["onepage"])
        cleanUp(off)
        let controller = launch()
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        try #require(!Self.frame.contains(NSEvent.mouseLocation), "the pointer is on another display")
        island.toggleTray(page: UnderTheNotchRules.pageID)
        try #require(island.openPage(on: Self.main) == UnderTheNotchRules.pageID)
        controller.settings.showsUnderTheNotch = false
        #expect(island.openPage(on: Self.main) == nil, "closed")
        // On another page, switching off leaves the tray open.
        controller.settings.showsUnderTheNotch = true
        island.toggleTray()
        try #require(island.openPage(on: Self.main) == "onepage")
        controller.settings.showsUnderTheNotch = false
        #expect(island.openPage(on: Self.main) == "onepage")
    }

    // MARK: Safe mode (§6)

    @Test("The marker is set while the page shows, once, and ends on the page going, the tray leaving open, a stop or a quit")
    func theMarker() throws {
        for end in ["disappear", "leaves open", "stop", "quit"] {
            let controller = launch()
            defer { cleanUp(controller) }
            let island = try #require(controller.island)
            island.toggleTray(page: UnderTheNotchRules.pageID)
            try #require(island.openPage(on: Self.main) == UnderTheNotchRules.pageID)
            controller.underTheNotchDidAppear()
            #expect(isMarked, "\(end): begun")
            controller.underTheNotchDidAppear()
            let orderIn = try #require(controller.firstShowModulesByOrderIn.keys.first)
            island.onPanelDidShow?(orderIn)
            controller.underTheNotchIslandStateChanged(on: 2, isTrayOpen: false)
            #expect(isMarked, "\(end): rows updating, another unit, a show finishing leave it")
            switch end {
            case "disappear": controller.underTheNotchDidDisappear()
            case "leaves open": island.closeTray()
            case "stop": controller.settings.isEnabled = false
            default: controller.prepareForTermination()
            }
            #expect(!isMarked, "\(end): ended")
        }
    }

    @Test("The Island opening its tray on the page begins the marker before any view draws; on another page it doesn't")
    func theIslandBeginsTheMarker() throws {
        let controller = launch()
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        island.toggleTray()
        try #require(island.openPage(on: Self.main) == "onepage")
        #expect(!isMarked, "the module's page")
        island.closeTray()
        island.toggleTray(page: UnderTheNotchRules.pageID)
        try #require(island.openPage(on: Self.main) == UnderTheNotchRules.pageID)
        #expect(isMarked, "the tray opened on the page, with nothing drawn")
        island.closeTray()
        #expect(!isMarked)
    }

    @Test("A change of main display with the tray open on the page: the tray closing still ends the marker")
    func aMainDisplayChangeCantLeakTheMarker() throws {
        let controller = launch()
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        island.toggleTray(page: UnderTheNotchRules.pageID)
        try #require(island.openPage(on: Self.main) == UnderTheNotchRules.pageID)
        controller.underTheNotchDidAppear()
        try #require(isMarked)
        // The main display is now another one; the tray on the old one closes.
        controller.underTheNotch.mainDisplayID = { 2 }
        island.closeTray()
        #expect(!isMarked, "no unit's tray shows the page")
    }

    @Test("A crash while the page shows, two launches in a row, keeps the suite off")
    func twoCrashesKeepTheSuiteOff() {
        defer { store.removePersistentDomain(forName: suiteName) }
        for _ in 0 ..< 2 {
            let launch = NotchSafeMode(store: store)
            launch.beginLaunch()
            let suite = NotchSuiteController(safeMode: launch, modules: [], usesSystemPermissions: false)
            suite.underTheNotchDidAppear()
            // The process dies here: nothing ends the marker.
        }
        let third = NotchSafeMode(store: store)
        third.beginLaunch()
        #expect(third.isKeptOff(SafeModeLedger.shell))
        // A clean show in between clears the strike.
        store.removePersistentDomain(forName: suiteName)
        let first = NotchSafeMode(store: store)
        first.beginLaunch()
        let suite = NotchSuiteController(safeMode: first, modules: [], usesSystemPermissions: false)
        suite.underTheNotchDidAppear()
        suite.underTheNotchDidDisappear()
        let next = NotchSafeMode(store: store)
        next.beginLaunch()
        #expect(!next.hasStrike(SafeModeLedger.shell))
    }

    @Test("The first show's path is unchanged: drawing the page marks the first show and no module of its name")
    func theFirstShow() throws {
        let controller = launch()
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        let orderIn = UUID()
        island.onPanelWillShow?(orderIn, [UnderTheNotchRules.pageID])
        #expect(store.object(forKey: NotchSafeMode.markerKey(SafeModeLedger.firstShow)) != nil)
        #expect(store.object(forKey: NotchSafeMode.markerKey(UnderTheNotchRules.pageID.rawValue)) == nil)
        island.onPanelDidShow?(orderIn)
        #expect(store.object(forKey: NotchSafeMode.markerKey(SafeModeLedger.firstShow)) == nil)
    }

    // MARK: The real view: one read per open, none while closed

    @Test("The page's view reads once as it shows and sets the marker; nothing while it isn't shown; it ends the marker as it goes", .requiresDrawing)
    func theViewReadsOncePerOpen() async throws {
        let appState = AppState()
        appState.menuBarManager.sectionController = RecordingSectionController()
        let directory = FileManager.default.temporaryDirectory.appending(path: "UnderTheNotchSuiteTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let positionStore = UnderTheNotchPresenceTests.store(in: directory)
        let asked = Count()
        let controller = launch(appState: appState, asked: asked)
        defer { cleanUp(controller) }
        controller.underTheNotch.store = { positionStore }
        let reads = Count()
        let defaults = store
        let marked: @MainActor () -> Bool = { defaults.object(forKey: Self.markerKey) != nil }
        let presence = appState.nativeOverflowPresence
        let readDone: @MainActor () -> Bool = { marked() && reads.value > 0 && !presence.isListing }
        let unmarked: @MainActor () -> Bool = { !marked() }
        let never: @MainActor () -> Bool = { false }
        let bar = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [])
        let table = PositionTable(raw: [:])
        await NativeOverflowSignals.$listingInputs.withValue({ _ in
            reads.value += 1
            return (bar, table)
        }) {
            try? await Task.sleep(for: .milliseconds(100))
            #expect(reads.value == 0, "nothing before the page shows")
            let render = OffscreenRender(
                AnyView(UnderTheNotchPageView(suite: controller).environment(\.notchDisplayID, Self.main)),
                size: CGSize(width: 400, height: 300)
            )
            #expect(await render.settle(within: .seconds(20), until: readDone))
            #expect(reads.value == 1, "one read as it shows")
            #expect(marked())
            // Redrawn by the presence's updates: no second read.
            presence.refresh(displays: [Self.main]) { _ in .inactive }
            await render.settle(within: .milliseconds(300), until: never)
            #expect(reads.value == 1, "following the presence reads nothing more")
            render.host.rootView = AnyView(EmptyView())
            #expect(await render.settle(within: .seconds(20), until: unmarked), "ended as the page went")
            await render.settle(within: .milliseconds(300), until: never)
            #expect(reads.value == 1, "nothing while it isn't shown")
        }
        #expect(asked.value == 0, "switched on, shown and gone: nothing asked")
    }

    @Test("Switched on across a relaunch, the suite asks for no permission for the page")
    func aRelaunchAsksNothing() {
        let asked = Count()
        for _ in 0 ..< 2 {
            let controller = launch(asked: asked)
            controller.underTheNotchDidAppear()
            controller.underTheNotchDidDisappear()
            controller.prepareForTermination()
        }
        store.removePersistentDomain(forName: suiteName)
        #expect(asked.value == 0)
    }
}
