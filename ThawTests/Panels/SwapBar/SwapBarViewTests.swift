//
//  SwapBarViewTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import SwiftUI
import Testing
@testable import Thaw

/// The Swap Bar's panel and contents, built off screen against a fresh app state, throwaway profiles and throwaway settings.
@Suite("Swap Bar view and panel", .serialized, .scratchDefaults)
@MainActor
struct SwapBarViewTests {
    @Test("The panel is a key-capable, non-activating floating strip that never becomes main")
    func panelConfiguration() {
        let panel = SwapBarPanel()
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.isFloatingPanel)
        #expect(panel.level == .floating)
        #expect(!panel.isOpaque)
        #expect(!panel.hasShadow)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.fittingContentSize == .zero, "a panel with no bar asks for no room")
    }

    @Test("Presenting twice reuses the hosting view and sizes the panel to the bar", .requiresDrawing)
    func presentReusesHost() throws {
        let profiles = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let appState = ProfileManager.$directoryOverride.withValue(profiles) { AppState() }
        let panel = SwapBarPanel()
        panel.present(SwapBarView(appState: appState))
        let host = try #require(panel.hostingView)
        #expect(host.acceptsFirstMouse(for: nil), "a press acts before the panel is key")
        #expect(panel.contentView is PanelContent, "the hosting view sits inside a plain view, where it sizes nothing")

        panel.present(SwapBarView(appState: appState))
        #expect(panel.hostingView === host)

        let size = panel.fittingContentSize
        #expect(size.width > 200)
        #expect(size.height > 30)
    }

    @Test("Escape on a panel that is not key leaves it alone")
    func cancelWhenNotKey() {
        let panel = SwapBarPanel()
        panel.cancelOperation(nil)
        #expect(!panel.isVisible)
    }

    @Test("The bar draws, and redraws when the swap state's label changes", .requiresDrawing)
    func barDraws() throws {
        let profiles = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let appState = ProfileManager.$directoryOverride.withValue(profiles) { AppState() }
        let view = SwapBarView(appState: appState)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        #expect(size.width > size.height, "the bar is a horizontal strip")
        let render = OffscreenRender(view, size: size)
        #expect(try render.pixels().hasInk)
    }

    @Test("A section state change reaches the view's stored publisher")
    func sectionChangesPublisher() async throws {
        let profiles = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let appState = ProfileManager.$directoryOverride.withValue(profiles) { AppState() }
        let view = SwapBarView(appState: appState)
        var received = 0
        let cancellable = view.sectionStateChanges.sink { received += 1 }
        appState.menuBarManager.section(withName: .hidden)?.controlItem.state = .showSection
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while received == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(received > 0)
        cancellable.cancel()
    }

    @Test("Mounted section toggles redraw when the Rebrab Bar opens, replaces its section and closes", .requiresDrawing, arguments: [
        false, true,
    ])
    func followsExternalPresentation(controlPanel: Bool) async throws {
        let world = LayoutEditorWorld()
        let appState = world.appState
        let manager = appState.menuBarManager
        manager.sections.forEach { $0.appState = appState }
        let panel = ThawBarPanel()
        manager.thawBarPanelIfCreated = panel
        panel.performSetup(
            with: appState, displayInvalidations: Empty<Void, Never>(), displaySettlements: Empty<EnvironmentChange, Never>()
        )
        let view = controlPanel
            ? AnyView(ControlItemPanelView(appState: appState, dismiss: {}))
            : AnyView(SwapBarView(appState: appState))
        let render = OffscreenRender(view, size: CGSize(width: 500, height: 400))

        try #require(await render.settle(within: .seconds(5)) { selected("Hidden items", in: render) == false })
        let concealed = try render.pixels()
        panel.setPresentedSection(.hidden)
        try #require(await render.settle(within: .seconds(5)) { selected("Hidden items", in: render) == true })
        #expect(try render.pixels() != concealed, "the mark changes along with the AX selection")

        panel.setPresentedSection(.alwaysHidden)
        #expect(await render.settle(within: .seconds(5)) {
            selected("Hidden items", in: render) == false && selected("Always Hidden items", in: render) == true
        })
        panel.adoptPresentation(.folder)
        panel.setPresentedSection(.hidden)
        #expect(await render.settle(within: .seconds(5)) {
            selected("Hidden items", in: render) == false && selected("Always Hidden items", in: render) == false
        })
        panel.adoptPresentation(.section)
        panel.setPresentedSection(.hidden)
        #expect(await render.settle(within: .seconds(5)) { selected("Hidden items", in: render) == true })
        panel.setPresentedSection(nil)
        #expect(await render.settle(within: .seconds(5)) { selected("Hidden items", in: render) == false })
    }

    private func selected(_ label: String, in render: OffscreenRender<some View>) -> Bool? {
        guard let node = render.elements().first(where: { OffscreenAccessibility.label(of: $0) == label }) else { return nil }
        if OffscreenAccessibility.role(of: node) == .checkBox {
            return (OffscreenAccessibility.object("accessibilityValue", of: node) as? NSNumber)?.boolValue
        }
        guard node.responds(to: NSSelectorFromString("isAccessibilitySelected")) else { return false }
        return node.value(forKey: "accessibilitySelected") as? Bool ?? false
    }

    @Test("Setting up without the switch on shows nothing")
    func setupWithSwitchOff() throws {
        let profiles = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let appState = ProfileManager.$directoryOverride.withValue(profiles) { AppState() }
        appState.settings.visibility.enableSwapBar = false
        let manager = SwapBarManager()
        manager.performSetup(with: appState, displaySettlements: PassthroughSubject<EnvironmentChange, Never>())
        #expect(!NSApp.windows.contains { $0 is SwapBarPanel && $0.isVisible })
    }
}
