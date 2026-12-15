//
//  LayoutBarViewReleaseTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// A Layout bar's views are released once nothing else holds them (#338). Each view runs observation tasks over
/// long-lived models, which end only when the view cancels them in its deinit; a task that kept its view alive would keep
/// the view, and its window, for good. Run on unfixed code, these passed: the views are released, with the observations
/// fired or not. The window of a closed bar was still alive then, with its content gone and nothing of ours left to hold
/// it, so that is AppKit's own drag-destination registry in the test host (#326, #338), and is not asserted here.
@MainActor
@Suite("Layout bar view release", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct LayoutBarViewReleaseTests {
    private typealias World = LayoutEditorWorld

    /// What a test may still ask about, weakly.
    private struct Refs {
        weak var scrollView: LayoutBarScrollView?
        weak var container: LayoutBarContainer?
        weak var itemView: LayoutBarItemView?
        weak var window: NSWindow?
    }

    /// Turns of the main actor and run loop, for tasks to start, observe and finish, and for deferred deinits to run.
    private func drain() async {
        for _ in 0 ..< 20 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Makes one tile and drops it. With `fire`, each observation it holds runs its loop body once first.
    private func tile(_ item: MenuBarItem, fire: Bool, in world: World) async -> Refs {
        let view = LayoutBarItemView(appState: world.appState, item: item)
        let refs = Refs(itemView: view)
        await drain()
        if fire {
            await fireObservations(world, items: [item, World.item("Beta")])
        }
        return refs
    }

    /// Changes what the views observe that a test can write (the app-icon setting, the Always Hidden setting, the Thaw icon
    /// setting and the groups) and puts it back, so each loop runs its body once: that is where a strong binding of the
    /// view would sit.
    private func fireObservations(_ world: World, items: [MenuBarItem]) async {
        let layout = world.appState.settings.layout
        let general = world.appState.settings.general
        let appIcons = layout.alwaysUseAppIconForMenuBarItems, alwaysHidden = layout.enableAlwaysHiddenSection
        let thawIcon = general.showThawIcon
        layout.alwaysUseAppIconForMenuBarItems = !appIcons
        layout.enableAlwaysHiddenSection = !alwaysHidden
        general.showThawIcon = !thawIcon
        let groups = world.appState.itemGroupManager
        let group = groups.createGroup(name: nil, items: items)
        await drain()
        layout.alwaysUseAppIconForMenuBarItems = appIcons
        layout.enableAlwaysHiddenSection = alwaysHidden
        general.showThawIcon = thawIcon
        if let group {
            groups.ungroup(.user(group.id))
        }
        await drain()
    }

    /// Makes one Visible bar in an offscreen window, closes the window and drops everything.
    private func bar(_ items: [MenuBarItem], fire: Bool, in world: World) async throws -> Refs {
        world.seat(items, in: .visible)
        let scrollView = LayoutBarScrollView(appState: world.appState, section: .visible)
        let frame = CGRect(x: 0, y: 0, width: 600, height: 48)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = frame
        let container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        container.rebuildViews()
        window.layoutIfNeeded()
        let itemView = scrollView.arrangedViews.lazy.compactMap { $0 as? LayoutBarItemView }.first
        let refs = Refs(scrollView: scrollView, container: container, itemView: itemView, window: window)
        await drain()
        if fire {
            await fireObservations(world, items: items)
        }
        window.contentView = nil
        window.close()
        return refs
    }

    @Test("A tile nothing holds is released, whether or not its observations ever fired", arguments: [false, true])
    func tileIsReleased(fire: Bool) async {
        let world = World()
        let refs = await tile(World.item("Alpha"), fire: fire, in: world)
        await drain()
        #expect(refs.itemView == nil, "the tile is still alive: something holds it (fire: \(fire))")
    }

    @Test("Rebrab's own tile, which also observes the icon settings, is released", arguments: [false, true])
    func controlTileIsReleased(fire: Bool) async {
        let world = World()
        let refs = await tile(World.item(.visibleControlItem), fire: fire, in: world)
        await drain()
        #expect(refs.itemView == nil, "the control tile is still alive (fire: \(fire))")
    }

    @Test("A bar in a closed window releases its scroll view, container and tiles", arguments: [false, true])
    func barViewsAreReleased(fire: Bool) async throws {
        let world = World()
        let refs = try await bar([World.item("Alpha"), World.item("Beta")], fire: fire, in: world)
        await drain()
        #expect(refs.itemView == nil, "a tile of the closed bar is still alive (fire: \(fire))")
        #expect(refs.container == nil, "the container is still alive (fire: \(fire))")
        #expect(refs.scrollView == nil, "the scroll view is still alive (fire: \(fire))")
    }
}
