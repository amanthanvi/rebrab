//
//  NotchOwnPageTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCore
import NotchCoreUI
import NotchIsland
import SwiftUI
import Testing
@testable import Thaw

/// A module that may offer a tray page, and keeps its context so a test can press its shortcut.
@MainActor
private final class PageModule: NotchModule {
    static let moduleID: ModuleID = "pager"
    static var contexts: [ModuleID: NotchModuleContext] = [:]
    let id: ModuleID
    private let offersPage: Bool

    init(id: ModuleID, offersPage: Bool) {
        self.id = id
        self.offersPage = offersPage
    }

    var trayPage: NotchTrayPage? {
        offersPage ? NotchTrayPage(id: id, title: id.rawValue, systemImage: "circle") { AnyView(EmptyView()) } : nil
    }

    func start(context: NotchModuleContext) throws {
        Self.contexts[id] = context
    }

    func stop() {}
}

/// A module's own shortcut (NS-SHELF-010) through the suite: the tray shortcut's admission,
/// and nothing for a module that isn't running or offers no page.
@MainActor
@Suite(.serialized, .scratchDefaults, .enabled(if: NSScreen.screens.first != nil))
struct NotchOwnPageTests {
    private let suiteName = "NotchOwnPageTests.\(UUID().uuidString)"

    private var store: UserDefaults {
        UserDefaults(suiteName: suiteName)!
    }

    /// Far off every display, so the windows the suite makes never draw where anyone sees them.
    private static let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)
    private static let metrics = NotchScreenMetrics(
        screenFrame: frame,
        notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32)
    )

    private static func entry(_ id: ModuleID, offersPage: Bool) -> NotchModuleEntry {
        NotchModuleEntry(
            type: PageModule.self,
            name: "Pager",
            summary: "A module with a page",
            systemImage: "circle",
            hasLanded: true,
            make: { PageModule(id: id, offersPage: offersPage) },
            id: id
        )
    }

    private func launch(enabled: Set<ModuleID> = ["pager", "plain"]) -> NotchSuiteController {
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        settings.enabledModules = enabled
        let controller = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [Self.entry("pager", offersPage: true), Self.entry("plain", offersPage: false), Self.entry("idle", offersPage: true)],
            markerWait: { try? await Task.sleep(for: .seconds(3600)) },
            screens: { [IslandScreen(displayID: 1, screen: NSScreen.screens[0], metrics: Self.metrics, barHeight: 38)] },
            usesSystemPermissions: false
        )
        controller.performSetup(with: AppState())
        return controller
    }

    private func cleanUp(_ controller: NotchSuiteController) {
        controller.prepareForTermination()
        PageModule.contexts = [:]
        store.removePersistentDomain(forName: suiteName)
    }

    @Test("A running module's shortcut opens the tray on its page, and a second press closes it")
    func opensOnItsPageAndCloses() throws {
        let controller = launch()
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        let context = try #require(PageModule.contexts["pager"])
        context.toggleOwnPage()
        #expect(island.openPage(on: 1) == "pager")
        context.toggleOwnPage()
        #expect(island.openPage(on: 1) == nil)
    }

    @Test("A module that offers no page, or isn't running, opens nothing")
    func noPageOrNotRunning() throws {
        let controller = launch()
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        try #require(PageModule.contexts["plain"]).toggleOwnPage()
        #expect(island.openPage(on: 1) == nil, "No page of its own")
        controller.toggleTray(onPageOf: "idle")
        #expect(controller.running["idle"] == nil)
        #expect(island.openPage(on: 1) == nil, "Not running")
        // A context kept after its module stopped does nothing either.
        let kept = try #require(PageModule.contexts["pager"])
        controller.settings.setModule("pager", enabled: false)
        controller.syncModules()
        kept.toggleOwnPage()
        #expect(island.openPage(on: 1) == nil, "Stopped")
    }

    @Test("While safe mode holds the first show, a module's shortcut opens nothing, as the tray shortcut doesn't")
    func safeModeHold() throws {
        // The last launch crashed during its first show with pager starting: pager starts alone,
        // and nothing shows until its marker clears.
        store.set("last", forKey: NotchSafeMode.lastLaunchKey)
        store.set("last", forKey: NotchSafeMode.markerKey("pager"))
        store.set("last", forKey: NotchSafeMode.markerKey(SafeModeLedger.firstShow))
        let controller = launch(enabled: ["pager"])
        defer { cleanUp(controller) }
        let island = try #require(controller.island)
        #expect(controller.isHoldingShows)
        try #require(PageModule.contexts["pager"]).toggleOwnPage()
        #expect(island.openPage(on: 1) == nil)
        controller.toggleTray()
        #expect(island.openPage(on: 1) == nil, "The tray shortcut is held the same way")
    }
}
