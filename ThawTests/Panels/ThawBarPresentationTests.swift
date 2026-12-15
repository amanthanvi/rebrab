//
//  ThawBarPresentationTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Rebrab Bar presentation", .serialized, .scratchDefaults)
struct ThawBarPresentationTests {
    private final class ChangedScreen: NSScreen {
        override var frame: NSRect { NSRect(x: -4000, y: 0, width: 800, height: 600) }
        override var visibleFrame: NSRect { frame }
        override var backingScaleFactor: CGFloat { 1 }
    }

    @MainActor
    private final class Fixture {
        let world = LayoutEditorWorld()
        let panel = ThawBarPanel(pointerLocation: { nil })
        let invalidations = PassthroughSubject<Void, Never>()
        let settlements = PassthroughSubject<EnvironmentChange, Never>()
        let workspace = NotificationCenter()
        let windows = NotificationCenter()
        let screen: NSScreen
        var freshScreen: NSScreen?
        let start = ContinuousClock.now
        var elapsed = Duration.zero
        var requestedDisplay: CGDirectDisplayID = 1
        var placedDisplay: CGDirectDisplayID?
        var activeDisplays: Set<CGDirectDisplayID> = [1, 2]
        var spaces: [CGDirectDisplayID: CGSSpaceID] = [1: 10, 2: 20]
        var separateSpaces = true
        var sharedSpace: CGSSpaceID = 0
        var adjustDisplay: (inout ThawBarDisplayContext) -> Void = { _ in }
        var duringPlace: ((Fixture) -> Void)?
        var duringOrder: ((Fixture) -> Void)?
        var duringMakeKey: ((Fixture) -> Void)?
        var duringKeyboardBegin: ((Fixture) -> Void)?
        var orders = 0
        var keyboardBegins = 0
        var hides = [MenuBarSectionName]()

        init() throws {
            screen = try #require(NSScreen.main)
            world.appState.menuBarManager.thawBarPanelIfCreated = panel
            panel.dismissesOnOutsideClick = false
            configureReads()
            configurePlacement()
            panel.performSetup(
                with: world.appState,
                displayInvalidations: invalidations,
                displaySettlements: settlements,
                workspaceNotifications: workspace,
                windowNotifications: windows
            )
        }

        private func configureReads() {
            panel.showing.environment.now = { [weak self] in self.map { $0.start.advanced(by: $0.elapsed) } ?? .now }
            panel.showing.environment.displayID = { [weak self] _ in self?.requestedDisplay ?? 0 }
            panel.showing.environment.attachedScreen = { [weak self] id in
                guard let self, activeDisplays.contains(id) else { return nil }
                return freshScreen ?? screen
            }
            panel.showing.environment.displayContext = { [weak self] id, screen in
                guard let self else { return ThawBarDisplayContext(displayID: id, screen: screen) }
                var display = ThawBarDisplayContext(displayID: id, screen: self.screen)
                display.quartzBounds = screen.frame
                display.frame = screen.frame
                display.visibleFrame = screen.visibleFrame
                display.scale = screen.backingScaleFactor
                display.isActive = true
                adjustDisplay(&display)
                return display
            }
            panel.showing.environment.windowDisplay = { [weak self] _ in self?.placedDisplay }
            panel.showing.environment.readSpace = { [weak self] id in self?.spaces[id] }
            panel.showing.environment.usesSeparateSpaces = { [weak self] in self?.separateSpaces ?? true }
            panel.showing.environment.sharedSpace = { [weak self] in self?.sharedSpace ?? 0 }
        }

        private func configurePlacement() {
            panel.showing.environment.setFrame = { [weak self] panel, frame in
                guard let self else { return }
                postWindowDisplay(placedDisplay)
                placedDisplay = requestedDisplay
                panel.setFrame(frame, display: true, animate: false)
                duringPlace?(self)
            }
            panel.showing.environment.present = { [weak self] panel, remainsCurrent in
                guard let self, remainsCurrent() else { return }
                postWindowDisplay(placedDisplay)
                placedDisplay = requestedDisplay
                orders += 1
                // The panel is shown, as the test asserts, but where nothing can be seen (ThawBarEntrance would fade it in).
                OffDesktop.treat(panel)
                panel.orderFrontRegardless()
                #expect(OffDesktop.isInvisible(panel), "the Bar is up where nothing can be seen")
                #expect(!panel.isKeyWindow, "and it holds no keys")
                duringOrder?(self)
            }
            panel.showing.environment.makeKey = { [weak self] _ in
                guard let self else { return }
                duringMakeKey?(self)
            }
            panel.showing.environment.beginKeyboardFocus = { [weak self] _ in
                guard let self else { return }
                keyboardBegins += 1
                duringKeyboardBegin?(self)
            }
            panel.showing.environment.hideSection = { [weak self] section in
                self?.hides.append(section.name)
                section.hide()
            }
        }

        func show(_ presentation: ThawBarPanel.Presentation = .section, shortcut: Bool = false) -> Bool {
            panel.show(section: .hidden, on: screen, triggeredByHotkey: shortcut ? .section : nil, presentation: presentation)
        }

        func postWindowDisplay(_ id: CGDirectDisplayID?) {
            placedDisplay = id
            windows.post(name: NSWindow.didChangeScreenNotification, object: panel)
        }

        func postSpaceChange() {
            workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        }
    }

    @Test("The Bar keeps a within-display drag and closes at an owned screen change", arguments: [false, true])
    func sameDisplayDragStaysAndWindowScreenChangeCloses(folder: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        #expect(fixture.show(folder ? .folder : .section))
        fixture.postWindowDisplay(1)
        #expect(fixture.panel.isVisible)
        fixture.postWindowDisplay(folder ? nil : 2)
        #expect(!fixture.panel.isVisible)
        #expect(fixture.hides == (folder ? [] : [.hidden]))
        #expect(fixture.panel.showing.currentBinding == nil)
    }

    @Test("A replacement ignores the old screen during placement and verifies its own after ordering", arguments: ["correct", "nil", "wrong"])
    func placementReplacesAWithBWithoutReadingA(finalScreen: String) throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        #expect(fixture.show())
        fixture.requestedDisplay = 2
        fixture.duringOrder = { fixture in
            if finalScreen == "nil" { fixture.postWindowDisplay(nil) }
            if finalScreen == "wrong" { fixture.postWindowDisplay(1) }
        }
        #expect(fixture.show() == (finalScreen == "correct"))
        #expect(fixture.panel.showing.currentBinding?.displayID == (finalScreen == "correct" ? 2 : nil))
        #expect(fixture.panel.isVisible == (finalScreen == "correct"))
    }

    @Test("A dismissed showing skips the remainder of setup", arguments: ["placement", "order", "makeKey", "keyboardBegin", "spaceDuringPlacement"])
    func dismissedOpeningDoesNotFinishSetup(when: String) throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        switch when {
        case "placement": fixture.duringPlace = { $0.panel.close() }
        case "order": fixture.duringOrder = { $0.panel.close() }
        case "makeKey": fixture.duringMakeKey = { $0.panel.close() }
        case "keyboardBegin": fixture.duringKeyboardBegin = { $0.panel.close() }
        default:
            fixture.duringPlace = {
                $0.spaces[1] = 11
                $0.postSpaceChange()
            }
        }
        #expect(!fixture.show(shortcut: true))
        #expect(fixture.orders == (["order", "makeKey", "keyboardBegin"].contains(when) ? 1 : 0))
        #expect(fixture.keyboardBegins == (when == "keyboardBegin" ? 1 : 0))
        #expect(!fixture.panel.hasPresentationWork)
        #expect(!fixture.panel.isVisible)
        #expect(!fixture.world.appState.navigationState.isThawBarPresented)
    }

    @Test("Re-entrancy during setFrame leaves the dismissed or replacement window at its own origin", arguments: [false, true])
    func interruptedPlacementCannotWriteTheOrigin(replaced: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        var frameAfterCallback: NSRect?
        fixture.duringPlace = { fixture in
            fixture.duringPlace = nil
            fixture.panel.close()
            if replaced {
                fixture.requestedDisplay = 2
                #expect(fixture.show(.folder))
            }
            fixture.panel.setFrameOrigin(NSPoint(x: fixture.screen.frame.midX, y: fixture.screen.frame.midY))
            frameAfterCallback = fixture.panel.frame
        }

        #expect(!fixture.show(shortcut: true))
        let expectedFrame = try #require(frameAfterCallback)
        #expect(fixture.panel.frame == expectedFrame)
        #expect(fixture.orders == (replaced ? 1 : 0))
        #expect(fixture.keyboardBegins == 0)
        #expect(fixture.panel.isVisible == replaced)
        #expect(fixture.panel.hasPresentationWork == replaced)
        #expect(fixture.panel.showing.currentBinding?.displayID == (replaced ? 2 : nil))
    }

    @Test("The cutoff dismisses a placing window even when its display and Space still match")
    func cutoffAppliesDuringPlacement() throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        fixture.duringPlace = {
            $0.elapsed = .seconds(1)
            $0.postSpaceChange()
        }
        #expect(!fixture.show())
        #expect(fixture.orders == 0)
        #expect(!fixture.panel.hasPresentationWork)
    }

    @Test("An early signal checks the fresh screen object even if the display ID and Space stay the same")
    func changedScreenObjectClosesTheBar() throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        #expect(fixture.show())
        fixture.freshScreen = ChangedScreen()
        fixture.elapsed = .milliseconds(100)
        fixture.invalidations.send()
        #expect(!fixture.panel.isVisible)
    }

    @Test("Same-context opening noise stays, but late activation or window migration closes", arguments: [false, true])
    func unchangedOpeningContextSurvivesActivation(windowMigration: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        fixture.duringPlace = { $0.postSpaceChange() }
        #expect(fixture.show())
        fixture.elapsed = .milliseconds(999)
        fixture.postSpaceChange()
        #expect(fixture.panel.isVisible)
        fixture.elapsed = .seconds(1)
        if windowMigration {
            fixture.postWindowDisplay(2)
        } else {
            fixture.postSpaceChange()
        }
        #expect(!fixture.panel.isVisible)
    }

    @Test("An early signal closes when a freshly read display field or known Space changes", arguments: [
        "quartzBounds", "frame", "visibleFrame", "scale", "notch", "active", "detached", "space",
    ])
    func changedContextClosesDuringActivationWindow(field: String) throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        #expect(fixture.show())
        fixture.elapsed = .milliseconds(100)
        fixture.adjustDisplay = {
            switch field {
            case "quartzBounds": $0.quartzBounds.origin.x += 20
            case "frame": $0.frame.origin.x += 20
            case "visibleFrame": $0.visibleFrame.size.height -= 20
            case "scale": $0.scale += 1
            case "notch": $0.hasNotch.toggle()
            case "active": $0.isActive = false
            default: break
            }
        }
        if field == "detached" { fixture.activeDisplays.remove(1) }
        if field == "space" { fixture.spaces[1] = 11 }
        fixture.invalidations.send()
        #expect(!fixture.panel.isVisible)
    }

    @Test("An unknown Space closes unless shared Spaces have a known fallback", arguments: [nil as CGSSpaceID?, 0])
    func unknownSpaceClosesAndSharedSpaceFallbackIsScoped(unknown: CGSSpaceID?) throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        fixture.spaces[1] = unknown
        fixture.sharedSpace = 10
        #expect(!fixture.show())
        fixture.separateSpaces = false
        #expect(fixture.show())
        fixture.sharedSpace = 0
        fixture.postSpaceChange()
        #expect(!fixture.panel.isVisible)
    }

    @Test("An unchanged settlement checks the replacement's own context", arguments: [false, true])
    func settlementChecksReplacementContext(staleReplacement: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        #expect(fixture.show())
        let first = try #require(fixture.panel.showing.currentBinding)
        fixture.invalidations.send()
        fixture.requestedDisplay = 2
        #expect(fixture.show())
        #expect(!fixture.panel.showing.isCurrent(first))
        if staleReplacement { fixture.spaces[2] = 21 }
        fixture.settlements.send(.none)
        #expect(fixture.panel.isVisible == !staleReplacement)
    }

    @Test("Ordinary close disarms the showing before handling any later screen or settlement signal")
    func closeClearsShowing() throws {
        let fixture = try Fixture()
        defer { fixture.panel.close() }
        #expect(fixture.show())
        fixture.panel.close()
        fixture.postWindowDisplay(nil)
        fixture.settlements.send(.none)
        #expect(fixture.panel.showing.currentBinding == nil)
        #expect(fixture.hides.isEmpty)
    }

    @Test("Section presentation is visible to observers through replacement and close")
    func publishesSectionPresentation() {
        let world = LayoutEditorWorld()
        let appState = world.appState
        let navigation = appState.navigationState
        let panel = ThawBarPanel()
        panel.performSetup(
            with: appState,
            displayInvalidations: Empty<Void, Never>(),
            displaySettlements: Empty<EnvironmentChange, Never>()
        )

        panel.setPresentedSection(.hidden)
        #expect(navigation.presentedThawBarSection == .hidden)
        panel.setPresentedSection(.alwaysHidden)
        #expect(navigation.presentedThawBarSection == .alwaysHidden)
        panel.adoptPresentation(.folder)
        panel.setPresentedSection(.hidden)
        #expect(navigation.presentedThawBarSection == nil)
        panel.adoptPresentation(.section)
        panel.setPresentedSection(.hidden)
        panel.close()
        #expect(navigation.presentedThawBarSection == nil)
    }

    @Test("A cold first show produces an onscreen panel without reopening")
    func coldFirstShow() async throws {
        let screen = try #require(NSScreen.main)
        let appState = AppState()
        let panel = ThawBarPanel()
        let originalPolicy = NSApp.activationPolicy()
        defer {
            panel.close()
            NSApp.setActivationPolicy(originalPolicy)
        }
        NSApp.setActivationPolicy(.accessory)
        panel.showing.environment.readSpace = { _ in 1 }
        panel.performSetup(
            with: appState,
            displayInvalidations: Empty<Void, Never>(completeImmediately: false),
            displaySettlements: Empty<EnvironmentChange, Never>(completeImmediately: false),
            workspaceNotifications: NotificationCenter(),
            windowNotifications: NotificationCenter()
        )
        // This test asserts on a panel that stays up. The dismissal monitor is
        // global, so a click anywhere, any app on the machine running the
        // suite, would close the panel between the show and the assertions.
        panel.dismissesOnOutsideClick = false
        // The real placement and ordering, with the entrance's fade-in and the keys taken out: the panel is treated as it is
        // ordered, and nothing asks for the keys.
        panel.showing.environment.present = { panel, remainsCurrent in
            guard remainsCurrent() else { return }
            OffDesktop.treat(panel)
            panel.orderFrontRegardless()
        }
        panel.showing.environment.makeKey = { _ in }
        panel.showing.environment.beginKeyboardFocus = { _ in }
        panel.show(section: .hidden, on: screen)
        #expect(OffDesktop.isInvisible(panel), "the Bar is up where nothing can be seen")
        #expect(!panel.isKeyWindow, "and it holds no keys")
        #expect(screen.visibleFrame.contains(panel.frame), "The first show must be placed before ordering front: \(panel.frame)")
        try await Task.sleep(for: .milliseconds(350))
        #expect(appState.navigationState.isThawBarPresented)
        #expect(panel.isVisible)
        #expect(panel.frame.width > 0 && panel.frame.height > 0)
        #expect(screen.visibleFrame.contains(panel.frame), "Reported open, but outside the visible display: \(panel.frame)")

        // The retained hosting view must still be placed when its size hasn't changed.
        panel.close()
        panel.setFrameOrigin(NSPoint(x: screen.frame.maxX, y: screen.frame.maxY))
        panel.show(section: .hidden, on: screen)
        #expect(panel.isVisible)
        #expect(screen.visibleFrame.contains(panel.frame), "Reopening must restore onscreen placement: \(panel.frame)")
    }
}
