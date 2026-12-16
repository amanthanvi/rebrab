//
//  ThawBarPointerPlacementTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Testing
@testable import Thaw

@MainActor
@Suite("Rebrab Bar pointer placement", .serialized, .scratchDefaults)
struct ThawBarPointerPlacementTests {
    @Test("Resizing retains the opening pointer after it leaves empty menu bar space",
          arguments: [ThawBarLocation.dynamic, .mousePointer], [true, false])
    func resizeRetainsOpeningPointer(location: ThawBarLocation, showsIcon: Bool) throws {
        try withPanel(location: location, showsIcon: showsIcon) { fixture in
            let openingX = try #require(fixture.pointer.location?.x)
            fixture.show()
            fixture.pointer.location = CGPoint(x: fixture.screen.frame.maxX - 20, y: fixture.screen.frame.midY)
            fixture.pointer.inEmptyMenuBarSpace = false

            for width: CGFloat in [160, 320] {
                fixture.resize(width: width)
                #expect(abs(fixture.panel.frame.midX - openingX) < 1)
            }
        }
    }

    @Test("Reopening captures the new pointer rather than retaining the previous open")
    func reopeningCapturesNewPointer() throws {
        try withPanel { fixture in
            fixture.show()
            fixture.panel.close()
            let nextX = fixture.screen.frame.minX + fixture.screen.frame.width * 0.65
            fixture.pointer.location = CGPoint(x: nextX, y: fixture.screen.frame.maxY - 10)
            fixture.show()
            fixture.pointer.location = nil
            fixture.resize(width: 160)

            #expect(abs(fixture.panel.frame.midX - nextX) < 1)
        }
    }

    @Test("Reopening away from empty menu bar space clears the old pointer anchor",
          arguments: [true, false])
    func reopeningClearsPointerAnchor(hasPointer: Bool) throws {
        try withPanel { fixture in
            fixture.show()
            fixture.panel.close()
            fixture.pointer.inEmptyMenuBarSpace = false
            if !hasPointer {
                fixture.pointer.location = nil
            }
            fixture.show()
            fixture.resize(width: 160)

            #expect(abs(fixture.panel.frame.maxX - fixture.screen.frame.maxX) < 1)
        }
    }

    @Test("A non-pointer placement on the next open does not reuse the old anchor",
          arguments: [ThawBarLocation.leftAligned, .rightAligned])
    func changingPlacementClearsPointerAnchor(location: ThawBarLocation) throws {
        try withPanel { fixture in
            fixture.show()
            fixture.panel.close()
            fixture.appState.settings.displaySettings.globalConfiguration = .defaultConfiguration.withThawBarLocation(location)
            fixture.show()
            fixture.resize(width: 160)

            let expectedX = location == .leftAligned
                ? fixture.screen.frame.minX + 24
                : fixture.screen.frame.maxX - 160 - 24
            #expect(abs(fixture.panel.frame.minX - expectedX) < 1)
        }
    }

    @Test("Centered placement stays at the display midpoint as the Bar fills")
    func centerFollowsDisplay() throws {
        try withPanel(location: .centered) { fixture in
            fixture.show()
            fixture.pointer.location = nil
            for width: CGFloat in [160, 321] {
                fixture.resize(width: width)
                #expect(abs(fixture.panel.frame.midX - fixture.screen.frame.midX) < 1)
            }
        }
    }

    @Test("An opening icon takes precedence over a recorded pointer")
    func openingIconOverridesPointer() throws {
        try withPanel { fixture in
            let iconX = fixture.screen.frame.minX + fixture.screen.frame.width * 0.7
            fixture.show(openedFrom: CGRect(x: iconX - 12, y: 0, width: 24, height: 24))
            fixture.pointer.location = nil
            fixture.resize(width: 160)

            #expect(abs(fixture.panel.frame.midX - iconX) < 1)
        }
    }

    @Test("A retained pointer near either edge stays clamped as the panel grows", arguments: [true, false])
    func resizingClampsToScreen(leftEdge: Bool) throws {
        try withPanel { fixture in
            fixture.pointer.location = CGPoint(
                x: leftEdge ? fixture.screen.frame.minX + 2 : fixture.screen.frame.maxX - 2,
                y: fixture.screen.frame.maxY - 10
            )
            fixture.show()
            fixture.pointer.location = nil
            for width: CGFloat in [160, 320] {
                fixture.resize(width: width)
                let expectedX = leftEdge ? fixture.screen.frame.minX : fixture.screen.frame.maxX - width
                #expect(abs(fixture.panel.frame.minX - expectedX) < 1)
            }
        }
    }

    @Test("An armed Bar reanchors and clamps when AppKit changes its frame size")
    func appKitResizeReanchorsArmedBar() throws {
        try withPanel(location: .mousePointer) { fixture in
            let rightEdge = fixture.screen.frame.maxX
            fixture.pointer.location = CGPoint(x: rightEdge - 2, y: fixture.screen.frame.maxY - 10)
            fixture.show()
            let panel = fixture.panel
            try #require(panel.showing.armedBinding != nil)
            fixture.resize(width: 320)
            let originalFrame = panel.frame
            try #require(abs(originalFrame.maxX - rightEdge) < 1)

            // AppKit can change the size before a hosting-view layout gets a chance to refit it.
            let smaller = NSRect(origin: originalFrame.origin, size: NSSize(width: 160, height: originalFrame.height))
            panel.setFrame(smaller, display: false)
            #expect(abs(panel.frame.width - smaller.width) < 1)
            #expect(abs(panel.frame.maxX - rightEdge) < 1)

            panel.close()
            var closedFrame = originalFrame
            closedFrame.origin.x = fixture.screen.frame.minX + 24
            panel.setFrame(closedFrame, display: false)
            #expect(panel.frame.origin == closedFrame.origin)
        }
    }

    @Test("Hotkey placement still uses the live pointer in both axes")
    func hotkeyOverridesRecordedPointer() throws {
        try withPanel { fixture in
            fixture.appState.settings.thawBar.thawBarLocationOnHotkey = true
            fixture.show(triggeredByHotkey: .section)
            let moved = CGPoint(x: fixture.screen.frame.midX, y: fixture.screen.frame.midY)
            fixture.pointer.location = moved
            fixture.pointer.inEmptyMenuBarSpace = false
            fixture.resize(width: 160)

            #expect(abs(fixture.panel.frame.midX - moved.x) < 1)
            #expect(abs(fixture.panel.frame.midY - moved.y) < 1)
        }
    }

    @Test("The pointer shortcut opens a keyboard Bar even when Hidden fits inline, then closes it without changing settings",
          arguments: [true, false])
    func pointerShortcutIsOnlyForThisOpening(alreadyInline: Bool) throws {
        try withPanel(location: .leftAligned) { fixture in
            let manager = fixture.appState.menuBarManager
            let controller = RecordingSectionController()
            if alreadyInline {
                controller.revealedSection = .hidden
                controller.hiddenSections.remove(.hidden)
                controller.onHideRevealedSections = { [weak controller] in
                    controller?.revealedSection = nil
                    controller?.hiddenSections.insert(.hidden)
                }
            }
            manager.sectionController = controller
            manager.thawBarPanelIfCreated = fixture.panel
            try #require(manager.section(withName: .hidden)).attachForTesting(fixture.appState)
            let displays = fixture.appState.settings.displaySettings
            displays.globalConfiguration = displays.globalConfiguration.withUseThawBar(false)
            let before = displays.snapshot
            let point = CGPoint(x: fixture.screen.frame.midX, y: fixture.screen.frame.midY)
            fixture.pointer.location = point
            MenuBarSection.$capacityForTesting.withValue(RevealCapacity(available: 4000, answer: .inactive)) {
                HotkeyAction.toggleThawBarAtPointer.perform(appState: fixture.appState)
            }
            let panel = fixture.panel
            try #require(panel.isVisible && panel.currentSection == .hidden)
            #expect(panel.showing.currentBinding?.displayID == fixture.screen.displayID)
            #expect(controller.shownSections.isEmpty && controller.revealedSection == nil)
            #expect(panel.keyboardFocus.isActive && !manager.showOnHoverAllowed)
            #expect(displays.snapshot == before)
            #expect(!fixture.appState.settings.thawBar.thawBarLocationOnHotkey)
            fixture.resize(width: 160)
            #expect(abs(panel.frame.midX - point.x) < 1 && abs(panel.frame.midY - point.y) < 1)

            HotkeyAction.toggleThawBarAtPointer.perform(appState: fixture.appState)
            #expect(!panel.isVisible && panel.currentSection == nil)
            #expect(manager.showOnHoverAllowed && displays.snapshot == before)

            fixture.show(triggeredByHotkey: .section)
            fixture.resize(width: 160)
            #expect(abs(panel.frame.minX - fixture.screen.frame.minX - 24) < 1, "The ordinary shortcut uses Location again")
        }
    }

    private func withPanel(
        location: ThawBarLocation = .dynamic,
        showsIcon: Bool = false,
        _ body: (PlacementFixture) throws -> Void
    ) throws {
        let previousPolicy = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(previousPolicy) }
        let fixture = try PlacementFixture(location: location, showsIcon: showsIcon)
        defer { fixture.panel.close() }
        try body(fixture)
    }
}

@MainActor
private struct PlacementFixture {
    final class Pointer {
        var location: CGPoint?
        var inEmptyMenuBarSpace = true
    }

    final class SizedView: NSView {
        var measuredSize = NSSize.zero

        override var intrinsicContentSize: NSSize {
            measuredSize
        }
    }

    let screen: NSScreen
    let appState: AppState
    let panel: ThawBarPanel
    let pointer = Pointer()

    init(location: ThawBarLocation, showsIcon: Bool) throws {
        screen = try #require(NSScreen.screenWithMouseOrMain)
        appState = AppState()
        appState.settings.general.showThawIcon = showsIcon
        appState.settings.thawBar.thawBarLocationOnHotkey = false
        appState.settings.displaySettings.configurations = [:]
        appState.settings.displaySettings.globalConfiguration = .defaultConfiguration.withThawBarLocation(location)
        pointer.location = CGPoint(x: screen.frame.minX + screen.frame.width * 0.35, y: screen.frame.maxY - 10)
        let pointer = pointer
        panel = ThawBarPanel(
            pointerLocation: { pointer.location },
            pointerInEmptyMenuBarSpace: { _, _ in pointer.inEmptyMenuBarSpace }
        )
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
    }

    func show(triggeredByHotkey: SectionShortcut? = nil, openedFrom iconFrame: CGRect? = nil) {
        // Folder presentation avoids section capture.
        panel.show(
            section: .hidden,
            on: screen,
            triggeredByHotkey: triggeredByHotkey,
            presentation: .folder,
            openedFrom: iconFrame
        )
    }

    func resize(width: CGFloat) {
        guard let binding = panel.showing.currentBinding else { return }
        let view = SizedView()
        view.measuredSize = NSSize(width: width, height: 40)
        panel.contentView = view
        panel.resizeToContent(on: screen, binding: binding)
    }
}
