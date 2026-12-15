//
//  SearchPanelSizingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Testing
@testable import Thaw

/// The search used to be its panel's content view, so its hosting view could resize the panel show() and
/// fitFrame(isCollapsed:) size, as the HUD's did on the M1 gate. Inside PanelContent it sizes nothing, so the
/// panel keeps each frame it is given, on screen, opened and collapsed.
///
/// The panel is placed and ordered front without key, and show() itself isn't called: it would start the
/// panel's event monitors and refresh the item pictures.
@MainActor
@Suite("The search panel keeps the frame it is given", .serialized, .scratchDefaults)
struct SearchPanelSizingTests {
    @Test("Each layout settles at its own frame, open and then collapsed to the field", arguments: SearchPresentation.allCases)
    func settles(presentation: SearchPresentation) async throws {
        let world = LayoutEditorWorld()
        world.seat([LayoutEditorWorld.item("Alpha"), LayoutEditorWorld.item("Beta")])
        let panel = MenuBarSearchPanel()
        panel.performSetup(with: world.appState, displayInvalidations: PassthroughSubject<Void, Never>())
        let screen = try #require(NSScreen.screens.first)
        defer { panel.orderOut(nil) }

        panel.place(
            MenuBarSearchRootView(appState: world.appState, panel: panel, presentation: presentation),
            on: screen
        )
        // On its real frame, since that is what is asserted; clear and deaf to the pointer, so nothing is seen.
        OffDesktop.treat(panel)
        panel.orderFrontRegardless()
        try #require(OffDesktop.isInvisible(panel), "the panel is up where nothing can be seen")
        #expect(!panel.isKeyWindow, "and it holds no keys")
        #expect(panel.contentView is PanelContent)
        let shown = panel.frame
        #expect(shown == panel.frame(isCollapsed: presentation.isCollapsed(query: ""), on: screen))
        #expect(shown == shown.integral, "the panel is sized in whole points")
        try await Task.sleep(for: .milliseconds(600))
        #expect(panel.frame == shown, "nothing but the panel's own placing resized it")

        for isCollapsed in [true, false] {
            panel.fitFrame(isCollapsed: isCollapsed)
            let fitted = panel.frame
            #expect(fitted == panel.frame(isCollapsed: isCollapsed, on: screen))
            try await Task.sleep(for: .milliseconds(400))
            #expect(panel.frame == fitted, "nothing but fitFrame resized the panel")
        }

        let host = panel.hostingView
        panel.place(
            MenuBarSearchRootView(appState: world.appState, panel: panel, presentation: presentation),
            on: screen
        )
        #expect(panel.hostingView === host, "a second showing reuses the hosting view")
    }

    /// AppKit moves a window whose top is above the screen's visible frame down when it is ordered front, and under
    /// Where you left it that move read as the user's drag and was saved. A position saved at the very top opens
    /// where the panel places it, leaving the stored position as it was; a move after that is a drag and is saved.
    @Test("Where you left it, saved at the top of the screen, opens where it's placed and saves nothing; a drag saves")
    func savedAtTheTop() async throws {
        let world = LayoutEditorWorld()
        world.seat([LayoutEditorWorld.item("Alpha")])
        let panel = MenuBarSearchPanel()
        panel.performSetup(with: world.appState, displayInvalidations: PassthroughSubject<Void, Never>())
        let screen = try #require(NSScreen.screens.first)
        let uuid = try #require(SearchPanelDisplay(screen).uuid, "the screen has a UUID to save against")
        defer { panel.orderOut(nil) }
        let saved = SearchPanelSavedPosition(displayUUID: uuid, x: 137, y: 0)
        Defaults.set(saved.stored, forKey: .menuBarSearchSavedPosition)
        panel.placement = .saved

        panel.place(
            MenuBarSearchRootView(appState: world.appState, panel: panel, presentation: .extended),
            on: screen
        )
        OffDesktop.treat(panel)
        panel.orderFrontRegardless()
        try #require(OffDesktop.isInvisible(panel), "the panel is up where nothing can be seen")
        #expect(!panel.isKeyWindow, "and it holds no keys")
        try await Task.sleep(for: .milliseconds(400))
        #expect(panel.frame.maxY <= screen.visibleFrame.maxY, "the window's top is inside the visible frame")
        #expect(panel.frame == panel.frame(isCollapsed: SearchPresentation.extended.isCollapsed(query: ""), on: screen), "AppKit moved nothing")
        #expect(MenuBarSearchPanel.savedPosition == saved, "opening left the stored position as it was")

        panel.setFrameOrigin(CGPoint(x: panel.frame.minX + 30, y: panel.frame.minY - 50))
        try await Task.sleep(for: .milliseconds(200))
        #expect(MenuBarSearchPanel.savedPosition == SearchPanelGeometry.savedPosition(for: panel.frame, on: SearchPanelDisplay(screen)), "a drag is saved")
        #expect(MenuBarSearchPanel.savedPosition != saved)
    }
}
