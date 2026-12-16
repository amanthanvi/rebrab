//
//  NotchSuiteController+Displays.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import NotchAudio
import NotchCoreUI
import NotchIsland

/// S2's glue (ADR 0016 §1): which displays the Island draws on (NS-SURF-011), the right ear's
/// reservation (MB-OVF-010), the settled menu frame behind the left ear and the Floating Capsule,
/// and the capsule ordered out while a hidden section shows.
extension NotchSuiteController {
    // MARK: Displays

    var followsActiveDisplay: Bool {
        isRunning && settings.displayChoice == .followActive
    }

    /// Window focus can move the active menu bar without changing apps or Spaces.
    func activeDisplayChanged() {
        guard followsActiveDisplay else { return }
        island?.refreshScreens()
    }

    /// The screens to draw on, by the display choice: the notch where there is one, the Floating
    /// Capsule elsewhere. A capsule needs room in the bar's middle and is ordered out while a
    /// hidden section is shown, since hidden items expand into that middle.
    func islandScreens(forcesCapsule: Bool? = nil, hidesCapsule: Bool? = nil) -> [IslandScreen] {
        let forcesCapsule = forcesCapsule ?? self.forcesCapsule
        let hidesCapsule = hidesCapsule ?? isHiddenSectionShown
        let primary = NSScreen.screens.first
        let candidates: [(screen: NSScreen, candidate: DisplayCandidate)] = NSScreen.screens.compactMap { screen in
            guard let identity = Bridging.getDisplayUUIDString(for: screen.displayID) else { return nil }
            let hasNotch = screen.frameOfNotch != nil && !forcesCapsule
            return (screen, DisplayCandidate(identity: identity, hasNotch: hasNotch, isMain: screen == primary))
        }
        let chosen = Set(settings.displayChoice.displays(
            among: candidates.map(\.candidate),
            active: Bridging.getActiveMenuBarDisplayUUID(),
            showsWithoutNotch: settings.showsWithoutNotch
        ))
        let previouslyWaitingDisplays = Set(waitingCapsuleScreens.map(\.displayID))
        var followsCrowdingItems = false
        // Keep waiting displays during a reveal. The next visible pass filters them again.
        var waiting = hidesCapsule ? waitingCapsuleScreens : []
        let chosenScreens: [IslandScreen] = candidates.compactMap { screen, candidate in
            guard chosen.contains(candidate.identity) else { return nil }
            let barHeight = screen.getMenuBarHeightEstimate()
            if candidate.hasNotch, let notch = screen.frameOfNotch {
                return IslandScreen(
                    displayID: screen.displayID,
                    screen: screen,
                    metrics: NotchScreenMetrics(screenFrame: screen.frame, notch: notch),
                    barHeight: barHeight
                )
            }
            guard !hidesCapsule else { return nil }
            let menuMaxX = menuFrames.capsuleFrame(for: screen)?.maxX
            let firstItem = firstItemMinX(on: screen)
            let screenFrame = islandScreenFrame(screen)
            let avoiding = forcesCapsule ? screen.frameOfNotch : nil
            func room(upTo item: CGFloat?) -> ClosedRange<CGFloat>? {
                IslandGeometry.capsuleRoom(menuMaxX: menuMaxX, firstItemMinX: item, screenFrame: screenFrame, avoiding: avoiding)
            }
            let capsule = IslandScreen.capsule(
                displayID: screen.displayID, screen: screen, room: room(upTo: firstItem), barHeight: barHeight, screenFrame: screenFrame
            )
            // A missing read keeps the capsule hidden and leaves its menu checks armed.
            if capsule == nil, menuMaxX != nil || previouslyWaitingDisplays.contains(screen.displayID) {
                waiting.append(screen)
                // Status items only need tracking when the menus alone would leave room.
                if firstItem != nil, IslandGeometry.capsulePill(room: room(upTo: nil), screenFrame: screenFrame, barHeight: barHeight) != nil {
                    followsCrowdingItems = true
                }
            }
            return capsule
        }
        capsuleWaitsForRoom = followsCrowdingItems
        waitingCapsuleScreens = waiting
        updateFollowsItems()
        return chosenScreens
    }

    /// Whether a hidden section is shown in the bar, where the capsule sits.
    var isHiddenSectionShown: Bool {
        appState?.menuBarManager.sectionController.revealedSection != nil
    }

    /// The left edge of the first status item drawn on a screen at or after `minX`, from the last
    /// walk. The walk reads the active display's bar, so another display's items may be missing.
    func firstItemMinX(on screen: NSScreen, from minX: CGFloat = -.infinity) -> CGFloat? {
        guard let items = appState?.itemManager.onScreenItemSnapshot.items else { return nil }
        return Self.firstItemMinX(
            items,
            chevrons: MenuBarItemAXProvider.nativeOverflowControlBounds(on: screen.displayID),
            display: CGDisplayBounds(screen.displayID),
            from: minX,
            screens: BarAxis.liveDisplayBounds()
        )
    }

    /// The left edge of the first thing drawn in a display's bar at or after `minX`, in CG-global
    /// coordinates: an item from the walk's snapshot, or macOS's overflow chevron. The walk strips
    /// the chevrons it recognizes, so their bounds come from the AX provider's cache (`chevrons`);
    /// one the walk kept still counts, as a backstop. System clones, a collapsed section divider (a
    /// sliver that marks a boundary, not an item) and items parked off the bar band don't count.
    nonisolated static func firstItemMinX(
        _ items: [MenuBarItem],
        chevrons: [CGRect] = [],
        display: CGRect,
        from minX: CGFloat,
        screens: [CGRect]
    ) -> CGFloat? {
        let itemEdges = items
            .filter { item in
                item.isOnScreen && item.bounds.width > 0 && display.contains(item.bounds.center) && item.bounds.minX >= minX
                    && !item.isSystemClone
                    && !(item.tag.matchesSectionBoundaryControlItem && item.bounds.width <= 3)
                    && !item.isParkedOffMenuBarBand(among: items, screens: screens)
            }
            .map(\.bounds.minX)
        let chevronEdges = chevrons
            .filter { $0.width > 0 && display.contains($0.center) && $0.minX >= minX }
            .map(\.minX)
        return (itemEdges + chevronEdges).min()
    }

    /// Whether moving items should re-read the screens: a capsule's room ends at the first item,
    /// and a capsule the items crowded out returns once they clear.
    nonisolated static func refreshesScreensForItems(hasCapsule: Bool, capsuleWaitsForRoom: Bool) -> Bool {
        hasCapsule || capsuleWaitsForRoom
    }

    /// The menu bar room the Island reserves on a display, in CG-global coordinates: the right
    /// ear beside the notch while the suite is on, live activity or not (MB-OVF-010).
    func reservedBounds(on displayID: CGDirectDisplayID) -> [CGRect] {
        guard let ear = island?.reservedRightEar(on: displayID) else { return [] }
        return [Self.coreGraphics(ear)]
    }

    private static func coreGraphics(_ rect: CGRect) -> CGRect {
        IslandGeometry.coreGraphicsRect(rect, mainScreenHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

    /// Asks the item manager to rebalance overflow when the reservation changed: the suite
    /// started or stopped, the ear width changed, or a notched display came, went or was chosen
    /// or dropped. Activities never change it.
    func reservationMayHaveChanged() {
        let latest = (island?.reservedRightEars ?? []).map(Self.coreGraphics)
        guard latest != lastReservation else { return }
        lastReservation = latest
        appState?.itemManager.scheduleOverflowRebalance(cause: .settingChanged, reason: .settingChange, immediate: true)
    }

    // MARK: Wiring

    /// The settings the Island reads directly: the ear width, the appearance and the hover haptic.
    func applyIslandSettings(_ island: IslandController) {
        island.earWidth = CGFloat(settings.earWidth)
        island.feel.appearance = settings.appearance
        island.feel.hoverHaptics = settings.hapticsOnHover
    }

    /// Connects the Island to the menu frames and settings it reads.
    func wireDisplays(_ island: IslandController) {
        applyIslandSettings(island)
        // Reduce Transparency and Increase Contrast keep the body black (NS-SURF-012).
        island.feel.displayOptions = .current()
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak island] _ in island?.feel.displayOptions = .current() }
            .store(in: &cancellables)
        island.applicationMenuFrame = { [weak self] screen in self?.menuFrames.leftEarFrame(for: screen) }
        island.onMenuFrameRecheck = { [weak self] screen in self?.menuFrames.recheck(screen) }
        island.waitingCapsuleScreens = { [weak self] in
            guard let self, !isHiddenSectionShown else { return [] }
            return waitingCapsuleScreens
        }
        island.firstItemMinX = { [weak self] screen in
            screen.frameOfNotch.flatMap { self?.firstItemMinX(on: screen, from: $0.maxX) }
        }
        island.onSurfacesChange = { [weak self] in
            self?.updateFollowsItems()
            self?.hudInputsChanged(.refresh)
            guard let self, let island = self.island else { return }
            store.setSurfaces(island.surfaces, inputs: arbitrationInputs)
            showArbitration()
            reservationMayHaveChanged()
        }
        menuFrames.onChange = { [weak self] in
            // The capsule's room and the left ear both follow the frame.
            self?.island?.refreshScreens()
            self?.island?.earInputsDidChange()
        }
    }

    /// Settles the menu frames on each app switch, and re-reads the capsule's room when a hidden
    /// section shows or hides, or the items move. Nothing here polls.
    func observeDisplays(_ appState: AppState) {
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.settleMenuFrames() }
            .store(in: &cancellables)
        appState.menuBarManager.revealedSectionChanges
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.island?.refreshScreens() }
            .store(in: &cancellables)
        updateFollowsItems()
        // The capsule's room ends at the first item, and the drawn right ear stops short of it.
        // Only while one of them is up: idle, only the switch below is tracked, so the item
        // walks cost the shell nothing.
        // The snapshot is what firstItemMinX reads for items: only what the walk saw on screen,
        // where the cache keeps concealed items' retained bounds. Chevrons come from the AX
        // provider's nativeOverflowControlBounds, not from this observation.
        let snapshot = appState.itemManager.onScreenItemSnapshot
        observers.append(Task { [weak self] in
            var last: [CGRect]?
            // Nil while nothing follows the items, so "not following" never reads as an empty bar:
            // following turning on with the snapshot already cleared still refreshes.
            for await bounds in Observations({ self?.followsItems == true ? snapshot.items.map(\.bounds) : nil }) {
                guard let bounds else {
                    last = nil
                    continue
                }
                // A walk that moved nothing costs nothing.
                guard bounds != last else { continue }
                last = bounds
                guard let self, let island else { continue }
                if capsuleWaitsForRoom {
                    island.recheckWaitingCapsuleMenus()
                }
                if Self.refreshesScreensForItems(hasCapsule: island.hasCapsule, capsuleWaitsForRoom: capsuleWaitsForRoom) {
                    island.refreshScreens()
                }
                island.earInputsDidChange()
            }
        })
        settleMenuFrames()
    }

    /// Whether anything drawn follows the status items now.
    func updateFollowsItems() {
        let latest = isRunning && (capsuleWaitsForRoom || island?.followsItems == true)
        if latest != followsItems {
            followsItems = latest
        }
    }

    /// Settles every screen's menu frame, as after an app switch.
    func settleMenuFrames() {
        menuFrames.settle(NSScreen.screens)
    }
}
