//
//  IslandTrayPageDisplayTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI
import Testing
@testable import NotchIsland

/// Each Island knows its display and gives it to its tray page (`\.notchDisplayID`), and offers
/// only the pages that its surface and display allow (NS-SURF-019's seam). Pages that say
/// nothing are offered everywhere, as before.
@MainActor
@Suite(.serialized, .onScreenPanels, .enabled(if: NSScreen.main != nil))
struct IslandTrayPageDisplayTests {
    /// What the probe page last read from its environment.
    private final class Seen {
        var displayID: CGDirectDisplayID??
    }

    private struct Probe: View {
        @Environment(\.notchDisplayID) private var displayID
        let seen: Seen

        var body: some View {
            seen.displayID = .some(displayID)
            return Color.clear
        }
    }

    private static let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)

    private static func notchScreen(_ displayID: CGDirectDisplayID) -> IslandScreen {
        let metrics = NotchScreenMetrics(screenFrame: frame, notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32))
        return IslandScreen(displayID: displayID, screen: NSScreen.main ?? NSScreen.screens[0], metrics: metrics, barHeight: 38)
    }

    private static func capsuleScreen(_ displayID: CGDirectDisplayID) -> IslandScreen? {
        IslandScreen.capsule(
            displayID: displayID,
            screen: NSScreen.main ?? NSScreen.screens[0],
            room: frame.minX + 600 ... frame.minX + 1100,
            barHeight: 24,
            screenFrame: frame
        )
    }

    /// A controller whose pages are "everywhere", one offered only on display 1's notch, and a
    /// probe that reads the display it's drawn for.
    private static func makeController(screens: [IslandScreen], seen: Seen) -> IslandController {
        let content = IslandContent(
            compactView: { _, _ in nil },
            bannerView: { _ in nil },
            pages: {
                [
                    NotchTrayPage(id: "probe", title: "Probe", systemImage: "circle") { AnyView(Probe(seen: seen)) },
                    NotchTrayPage(id: "everywhere", title: "Everywhere", systemImage: "circle") { AnyView(EmptyView()) },
                    NotchTrayPage(
                        id: "mainNotch",
                        title: "Main notch",
                        systemImage: "circle",
                        isAvailable: { surface, display in surface == .notch && display == 1 }
                    ) { AnyView(EmptyView()) },
                ]
            },
            defaultPage: { "probe" },
            dropPage: { nil },
            emptyTrayMessage: "Empty",
            accessibilityLabel: "Tray"
        )
        let controller = IslandController(
            content: content,
            traySettings: TrayMachine.Settings(autoHideDelay: 5),
            screens: { screens },
            visibility: { _ in .shown }
        )
        controller.pointerLocation = { .zero }
        return controller
    }

    private static func pageIDs(_ unit: IslandUnit) -> [ModuleID] {
        unit.model.pages.map(\.id)
    }

    @Test("A unit's model carries its screen's display, from the start and after an update")
    func modelCarriesTheDisplay() throws {
        let seen = Seen()
        let controller = Self.makeController(screens: [Self.notchScreen(1)], seen: seen)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.model.displayID == 1)
        var moved = Self.notchScreen(1)
        moved.displayID = 5
        unit.update(screen: moved)
        #expect(unit.model.displayID == 5, "Set even when nothing else about the screen changed")
    }

    @Test("The tray page reads its Island's display from the environment")
    func pageReadsTheDisplay() throws {
        let seen = Seen()
        let controller = Self.makeController(screens: [Self.notchScreen(1)], seen: seen)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        #expect(unit.appliedState == .expanded)
        #expect(controller.openPage(on: 1) == "probe")
        // Draw the unit's own model, as its panel does, settled open, so the page's body runs now.
        unit.model.state = .expanded
        unit.model.panelFrame = CGRect(x: 0, y: 0, width: 600, height: 400)
        unit.model.bodyFrame = unit.model.panelFrame
        let host = NSHostingView(rootView: IslandView(model: unit.model))
        host.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        host.layoutSubtreeIfNeeded()
        #expect(seen.displayID == .some(1), "seen: \(String(describing: seen.displayID))")
    }

    @Test("A notch unit on the page's display offers it; another display's notch doesn't; the rest stay, in order")
    func notchUnitsFilterByDisplay() throws {
        let seen = Seen()
        let controller = Self.makeController(screens: [Self.notchScreen(1), Self.notchScreen(2)], seen: seen)
        controller.start()
        defer { controller.stop() }
        let main = try #require(controller.unit(for: 1))
        let other = try #require(controller.unit(for: 2))
        #expect(main.offeredPages.map(\.id) == ["probe", "everywhere", "mainNotch"])
        #expect(other.offeredPages.map(\.id) == ["probe", "everywhere"])
    }

    @Test("A capsule unit leaves out a page offered only on a notch, and keeps every other page")
    func capsuleLeavesItOut() throws {
        let capsule = try #require(Self.capsuleScreen(1))
        let seen = Seen()
        let controller = Self.makeController(screens: [capsule], seen: seen)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.screen.isCapsule)
        #expect(unit.offeredPages.map(\.id) == ["probe", "everywhere"])
    }

    @Test("Opening the tray shows the offered pages only")
    func openingUsesTheOfferedPages() throws {
        let seen = Seen()
        let controller = Self.makeController(screens: [Self.notchScreen(2)], seen: seen)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 2))
        controller.openTray()
        #expect(unit.appliedState == .expanded)
        #expect(Self.pageIDs(unit) == ["probe", "everywhere"], "Display 2's notch doesn't offer the main-notch page")
    }
}
