//
//  TooltipRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#5: a tooltip names no item behind a reveal lock. Each owner asks before it shows, ends its own
/// tooltip as it leaves its window or goes, and a relock or the Layout window's close ends whoever's is up. Every
/// controller is made inside the test's stand-in panel, so nothing is ordered in, and no window made here is shown.
@MainActor
@Suite("Reveal lock: tooltips", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct TooltipRevealLockTests {
    /// What the controllers made inside `run` show and dismiss.
    @MainActor
    final class Recorder {
        var shown: [String] = []
        var ownDismissals = 0
        var sharedDismissals = 0
        var isWindowVisible = true
        /// What the controller's owner answers in the first test.
        var allows = true

        var panel: CustomTooltipController.Panel {
            CustomTooltipController.Panel(
                show: { [self] text, _, _, _ in shown.append(text) },
                dismiss: { [self] owner in if owner == nil { sharedDismissals += 1 } else { ownDismissals += 1 } },
                isVisible: { [self] _ in isWindowVisible }
            )
        }

        func run(_ body: () async throws -> Void) async rethrows {
            try await CustomTooltipController.$panelForTesting.withValue(panel, operation: body)
        }
    }

    private static let pal = RevealLockListsWorld.item(app: "Pal", "Pal")
    private static let sol = RevealLockListsWorld.item(app: "Sol", "Sol")

    /// A window that is never ordered in, so a view in it has one.
    private func window(_ content: NSView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 48), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = content
        return window
    }

    private func container(_ section: MenuBarSectionName, _ lists: RevealLockListsWorld) throws -> (LayoutBarScrollView, LayoutBarContainer) {
        let scrollView = LayoutBarScrollView(appState: lists.appState, section: section, selection: LayoutSelectionModel { _ in })
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
        let container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        container.rebuildViews()
        return (scrollView, container)
    }

    @Test("A controller shows only on a window on screen while its owner allows, and its deinit ends its own tooltip alone")
    func controllerAsksAndEndsItsOwn() async {
        let recorder = Recorder()
        await recorder.run {
            let view = NSView()
            let window = window(view)
            var controller: CustomTooltipController? = CustomTooltipController(text: "Pal", view: view)
            controller?.canShow = { recorder.allows }
            controller?.scheduleShow(delay: 0)
            #expect(recorder.shown == ["Pal"])

            recorder.allows = false
            controller?.scheduleShow(delay: 0)
            #expect(recorder.shown == ["Pal"], "an item behind a lock since the hover began isn't named")
            recorder.allows = true
            recorder.isWindowVisible = false
            controller?.scheduleShow(delay: 0)
            #expect(recorder.shown == ["Pal"], "a window off screen shows nothing")

            let owned = recorder.ownDismissals
            controller = nil
            await RevealLockFixture.yield { recorder.ownDismissals > owned }
            #expect(recorder.ownDismissals == owned + 1 && recorder.sharedDismissals == 0, "its deinit ends its own tooltip, no one else's")
            withExtendedLifetime(window) {}
        }
    }

    @Test("A Layout tile names no item behind a lock for its host, and ends its tooltip as it leaves its window")
    func layoutTileAsksItsHost() async throws {
        let recorder = Recorder()
        try await recorder.run {
            let lists = try RevealLockListsWorld()
            lists.name([Self.pal])
            lists.world.seat([Self.pal], in: .visible)
            lists.assign([:])
            let (scrollView, container) = try container(.visible, lists)
            let window = window(scrollView)
            let tile = try #require(container.arrangedViews.lazy.compactMap { $0 as? LayoutBarItemView }.first)
            tile.tooltipController.scheduleShow(delay: 0)
            #expect(recorder.shown.count == 1)

            lists.assign([Self.pal.uniqueIdentifier: .hidden])
            tile.tooltipController.scheduleShow(delay: 0)
            #expect(recorder.shown.count == 1, "moved behind the lock while drawn: its tooltip says nothing")

            let owned = recorder.ownDismissals
            scrollView.removeFromSuperview()
            #expect(recorder.ownDismissals > owned, "leaving the window ends it")
            withExtendedLifetime(window) {}
        }
    }

    @Test("A folder icon's tile in a bar held through a relock, and its Rebrab Bar item, name no member that went behind the lock")
    func heldFolderTileNamesNoNewlyLockedMember() async throws {
        let recorder = Recorder()
        try await recorder.run {
            let lists = try RevealLockListsWorld()
            lists.name([Self.pal, Self.sol])
            lists.world.seat([Self.pal, Self.sol], in: .hidden)
            lists.assign([Self.pal.uniqueIdentifier: .hidden, Self.sol.uniqueIdentifier: .hidden])
            let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.pal, Self.sol]))
            let icon = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: GroupFolders.autosaveName(for: group.id), instanceIndex: 0))
            lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
            let (scrollView, container) = try container(.visible, lists)
            let window = window(scrollView)
            let tile = LayoutBarItemView(appState: lists.appState, item: icon)
            container.addSubview(tile)
            tile.tooltipController.scheduleShow(delay: 0)
            try #require(recorder.shown.count == 1 && recorder.shown[0].contains("Pal"), "shown while Hidden was open")

            // The hover begins while Hidden is open; the relock comes before its delay is up, and then it shows.
            tile.tooltipController.scheduleShow(delay: 60)
            lists.gate.relockAndHide(because: "a test relocks")
            tile.tooltipController.showNow()
            tile.tooltipController.cancel()
            #expect(recorder.shown.dropFirst() == [String(localized: "Folder")], "worked out as it shows: no locked member")

            // The Rebrab Bar's, before the app writes the saved label again a turn later.
            Defaults.store.set([GroupFolders.autosaveName(for: group.id): "Pal and Sol"], forKey: GroupFolders.labelsKey)
            let barItem = ThawBarItemClickView.Represented(item: icon, tooltipDelay: 0, leftClickAction: {}, rightClickAction: {}, onHover: { _ in })
            barItem.appState = lists.appState
            let barWindow = self.window(barItem)
            barItem.tooltipController.scheduleShow(delay: 0)
            #expect(recorder.shown.last == String(localized: "Folder"), "the Rebrab Bar's names no locked member either")
            withExtendedLifetime((window, barWindow)) {}
        }
    }

    @Test("A stand-in slot says nothing while its bar's section is locked for the host, and ends its tooltip as it leaves")
    func slotAsksItsSection() async throws {
        let recorder = Recorder()
        try await recorder.run {
            let lists = try RevealLockListsWorld()
            for (section, shows) in [(MenuBarSectionName.hidden, false), (.visible, true)] {
                let (scrollView, container) = try container(section, lists)
                let window = window(scrollView)
                let slot = LayoutOpaqueSlotView(descriptor: .governableExtra(menuExtraTitle: "Extra", displayName: "Extra", itemIdentifier: nil), runningApplications: [])
                container.addSubview(slot)
                let before = recorder.shown.count
                slot.tooltipController.scheduleShow(delay: 0)
                #expect((recorder.shown.count > before) == shows, "\(section.logString)'s slot")

                let owned = recorder.ownDismissals
                slot.removeFromSuperview()
                #expect(recorder.ownDismissals > owned, "leaving the window ends it")
                withExtendedLifetime(window) {}
            }
        }
    }

    @Test("A Rebrab Bar item names no item behind the lock, nor anything with no app state, and ends its tooltip as it leaves")
    func barItemAsksTheGate() async throws {
        let recorder = Recorder()
        try await recorder.run {
            let lists = try RevealLockListsWorld()
            lists.assign([Self.pal.uniqueIdentifier: .hidden])
            let cases: [(MenuBarItem, AppState?, Bool)] = [(Self.pal, lists.appState, false), (Self.sol, lists.appState, true), (Self.sol, nil, false)]
            for (item, appState, shows) in cases {
                let view = ThawBarItemClickView.Represented(
                    item: item, tooltipDelay: 0, leftClickAction: {}, rightClickAction: {}, onHover: { _ in }
                )
                view.appState = appState
                let window = window(view)
                let before = recorder.shown.count
                view.tooltipController.scheduleShow(delay: 0)
                #expect((recorder.shown.count > before) == shows, "\(item.title ?? ""), app state \(appState != nil)")

                let owned = recorder.ownDismissals
                window.contentView = nil
                #expect(recorder.ownDismissals > owned, "leaving the window ends it")
            }
        }
    }

    @Test("A relock, the settings process's with no bar included, and the Layout window's close end whoever's tooltip is up")
    func relockAndLayoutCloseEndTheSharedTooltip() async throws {
        let recorder = Recorder()
        try await recorder.run {
            let lists = try RevealLockListsWorld()
            lists.gate.relockAndHide(because: "a test relocks")
            #expect(recorder.sharedDismissals == 1)
            let unattached = RevealLockFixture.gate(RevealLockScript(), RevealLockClock(), lists.defaults)
            unattached.relockAndHide(because: "the settings process relocks")
            #expect(recorder.sharedDismissals == 2, "a gate with no menu bar manager, as the settings process's")
            LayoutDashboardWindow(onClose: {}).windowWillClose(Notification(name: NSWindow.willCloseNotification))
            #expect(recorder.sharedDismissals == 3)
        }
    }

    @Test("Zen's start ends whoever's tooltip is up once it ends a grant, a Layout window's own included")
    func zenStartEndsTheSharedTooltip() async throws {
        let recorder = Recorder()
        try await recorder.run {
            let lists = try RevealLockListsWorld()
            lists.gate.noteZenStarted()
            #expect(recorder.sharedDismissals == 0, "no grant ended: nothing it names changed")
            lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
            lists.gate.noteZenStarted()
            #expect(recorder.sharedDismissals == 1, "Hidden's grant ended")

            let host = UUID()
            lists.gate.presentationOpened(host)
            let opening = try #require(lists.gate.presentations.opening(of: host))
            try #require(lists.gate.presentations.install(lists.gate.grant(), for: [.hidden], in: host, opening: opening))
            lists.gate.noteZenStarted()
            #expect(recorder.sharedDismissals == 2, "the Layout window's own grant ended")
        }
    }

    @Test("A stand-in slot in a bar that keeps it says nothing once its item moves behind a lock in another section")
    func slotAsksItsOwnItem() async throws {
        let recorder = Recorder()
        try await recorder.run {
            let lists = try RevealLockListsWorld(locking: [.alwaysHidden])
            let extra = "com.apple.controlcenter:Extra"
            lists.assign([extra: .hidden])
            let (scrollView, container) = try container(.hidden, lists)
            let window = window(scrollView)
            let descriptor = LayoutOpaqueSlotDescriptor.governableExtra(menuExtraTitle: "Extra", displayName: "Extra", itemIdentifier: extra)
            let slot = LayoutOpaqueSlotView(descriptor: descriptor, runningApplications: [])
            container.addSubview(slot)
            slot.tooltipController.scheduleShow(delay: 0)
            #expect(recorder.shown.count == 1, "its item is in Hidden, which is open")

            lists.assign([extra: .alwaysHidden])
            slot.tooltipController.scheduleShow(delay: 0)
            #expect(recorder.shown.count == 1, "moved behind Always Hidden's lock: its slot names it no more")
            withExtendedLifetime(window) {}
        }
    }

    @Test("A held bar thaws and drops a stand-in slot, its label with it, once its item moves behind a lock")
    func heldBarDropsAScreenedSlot() throws {
        let lists = try RevealLockListsWorld(locking: [.alwaysHidden])
        let extra = "com.apple.controlcenter:Extra"
        lists.assign([extra: .hidden])
        let (scrollView, container) = try container(.hidden, lists)
        let slot = LayoutOpaqueSlotView(descriptor: .governableExtra(menuExtraTitle: "Extra", displayName: "Extra", itemIdentifier: extra), runningApplications: [])
        container.arrangedViews = [slot]
        container.acceptsViewUpdates = false
        container.screeningChanged()
        #expect(container.arrangedViews == [slot] && !container.acceptsViewUpdates, "its item is open: the held bar keeps it")

        lists.assign([extra: .alwaysHidden])
        container.screeningChanged()
        #expect(container.acceptsViewUpdates && slot.superview == nil, "the bar thawed and drew without it")
        withExtendedLifetime(scrollView) {}
    }
}
