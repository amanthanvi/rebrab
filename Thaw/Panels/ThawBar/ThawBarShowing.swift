//
//  ThawBarShowing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel

struct ThawBarDisplayContext: Equatable {
    let displayID: CGDirectDisplayID
    var quartzBounds: CGRect
    var frame: CGRect
    var visibleFrame: CGRect
    var scale: CGFloat
    var hasNotch: Bool
    var isActive: Bool

    init(displayID: CGDirectDisplayID, screen: NSScreen) {
        self.displayID = displayID
        quartzBounds = CGDisplayBounds(displayID)
        frame = screen.frame
        visibleFrame = screen.visibleFrame
        scale = screen.backingScaleFactor
        hasNotch = screen.hasNotch
        isActive = CGDisplayIsActive(displayID) != 0
    }
}

struct ThawBarShowingEnvironment {
    var now: () -> ContinuousClock.Instant = { .now }
    var displayID: (NSScreen) -> CGDirectDisplayID = { $0.displayID }
    var attachedScreen: (CGDirectDisplayID) -> NSScreen? = { NSScreen.screen(for: $0) }
    var displayContext: (CGDirectDisplayID, NSScreen) -> ThawBarDisplayContext = { ThawBarDisplayContext(displayID: $0, screen: $1) }
    var windowDisplay: (NSWindow) -> CGDirectDisplayID? = { $0.screen?.displayID }
    var readSpace: (CGDirectDisplayID) -> CGSSpaceID? = { Bridging.getCurrentSpaceID(for: $0) }
    var usesSeparateSpaces: () -> Bool = { NSScreen.screensHaveSeparateSpaces }
    var sharedSpace: () -> CGSSpaceID = { Bridging.getActiveSpaceID() }
    var setFrame: (ThawBarPanel, NSRect) -> Void = { $0.setFrame($1, display: true, animate: false) }
    var present: (ThawBarPanel, () -> Bool) -> Void = { panel, remainsCurrent in
        ThawBarEntrance.present(panel, remainsCurrent: remainsCurrent)
    }
    var makeKey: (ThawBarPanel) -> Void = { $0.makeKey() }
    var isKey: (ThawBarPanel) -> Bool = { $0.isKeyWindow }
    var beginKeyboardFocus: (ThawBarKeyboardFocus) -> Void = { $0.begin() }
    var hideSection: (MenuBarSection) -> Void = { $0.hide() }

    func space(on display: CGDirectDisplayID) -> CGSSpaceID? {
        if let space = readSpace(display), space > 0 { return space }
        guard !usesSeparateSpaces() else { return nil }
        let space = sharedSpace()
        return space > 0 ? space : nil
    }
}

/// A showing's geometry and Space, from provisional placement through dismissal.
final class ThawBarShowing {
    struct Binding: Equatable {
        let id: UInt64
        let displayID: CGDirectDisplayID
    }

    struct Opening {
        let binding: Binding
        let display: ThawBarDisplayContext
        let screen: NSScreen
        let space: CGSSpaceID
        let started: ContinuousClock.Instant
    }

    private enum Phase {
        case placing(Opening)
        case armed(Opening)

        var opening: Opening {
            switch self {
            case let .placing(opening), let .armed(opening): opening
            }
        }
    }

    var environment = ThawBarShowingEnvironment()
    private let diagLog = DiagLog(category: "ThawBarPanel")
    private var phase: Phase?
    private var generation: UInt64 = 0
    private var observers = Set<AnyCancellable>()

    func observe(
        _ panel: ThawBarPanel,
        invalidations: some Publisher<Void, Never>,
        settlements: some Publisher<EnvironmentChange, Never>,
        workspaceNotifications: NotificationCenter,
        windowNotifications: NotificationCenter
    ) {
        observers.removeAll()
        DisplayEnvironment.spaceOrDisplayChanges(merging: invalidations, center: workspaceNotifications)
            .sink { [weak self, weak panel] in
                if let panel { self?.environmentChanged(panel) }
            }
            .store(in: &observers)
        settlements.sink { [weak self, weak panel] _ in
            if let panel { self?.settled(panel) }
        }.store(in: &observers)
        windowNotifications.publisher(for: NSWindow.didChangeScreenNotification)
            .sink { [weak self, weak panel] notification in
                guard let panel, notification.object as? NSWindow === panel else { return }
                self?.windowDisplayChanged(panel)
            }
            .store(in: &observers)
        panel.publisher(for: \.frame).map(\.size)
            .removeDuplicates()
            .sink { [weak self, weak panel] _ in
                guard let panel, case let .armed(opening) = self?.phase else { return }
                panel.updateOrigin(for: opening.screen, binding: opening.binding)
            }
            .store(in: &observers)
    }

    func begin(on requestedScreen: NSScreen) -> Opening? {
        generation &+= 1
        phase = nil
        let id = environment.displayID(requestedScreen)
        guard let screen = environment.attachedScreen(id) else {
            diagLog.debug("show refused: display disconnected")
            return nil
        }
        let display = environment.displayContext(id, screen)
        guard display.isActive else {
            diagLog.debug("show refused: display inactive")
            return nil
        }
        guard let space = environment.space(on: id) else {
            diagLog.debug("show refused: Space unknown")
            return nil
        }
        let opening = Opening(binding: Binding(id: generation, displayID: id), display: display, screen: screen, space: space, started: environment.now())
        if restoreRemainsCurrent != nil, restoreBinding == nil { restoreBinding = opening.binding }
        phase = .placing(opening)
        return opening
    }

    var currentBinding: Binding? {
        phase?.opening.binding
    }

    var startedAt: ContinuousClock.Instant? {
        phase?.opening.started
    }

    /// Zen's end restoring a panel (#416): while set, the restore's own presentation (the first opening begun after it was
    /// set) stays current only while that restore does, so a stale restore neither installs the panel nor orders it front.
    var restoreRemainsCurrent: (@MainActor () -> Bool)? {
        didSet { restoreBinding = nil }
    }

    /// The opening the restore made, which its fence covers; any other is fenced by its binding alone.
    private(set) var restoreBinding: Binding?

    func isCurrent(_ binding: Binding) -> Bool {
        currentBinding == binding && !restoreIsStale(binding)
    }

    private func restoreIsStale(_ binding: Binding) -> Bool {
        binding == restoreBinding && restoreRemainsCurrent?() == false
    }

    var armedBinding: Binding? {
        guard case let .armed(opening) = phase else { return nil }
        return opening.binding
    }

    func logOpening(_ panel: ThawBarPanel, screen: NSScreen) {
        let menuBarHeight = screen.getMenuBarHeightEstimate()
        diagLog.notice("""
        show: window=\(Int(panel.windowNumber)) screen=\(Int(screen.displayID)) \
        backingScaleFactor=\(Double(screen.backingScaleFactor)) \
        hasNotch=\(screen.hasNotch) \
        menuBarHeight=\(Double(menuBarHeight)) \
        frame=(\(Double(screen.frame.minX)), \(Double(screen.frame.minY)), \
        \(Double(screen.frame.width)), \(Double(screen.frame.height))) \
        visibleFrame=(\(Double(screen.visibleFrame.minX)), \(Double(screen.visibleFrame.minY)), \
        \(Double(screen.visibleFrame.width)), \(Double(screen.visibleFrame.height)))
        """)
    }

    func arm(_ opening: Opening, in panel: ThawBarPanel) -> Bool {
        if currentBinding == opening.binding, restoreIsStale(opening.binding) {
            diagLog.debug("show refused: the restore it belonged to is stale")
            // Only the attempted panel goes (r3 amendment 2): no section hide, and every grant is kept.
            panel.handsOverRevealOf = MenuBarSection.Name.allCases
            panel.close()
            return false
        }
        guard isCurrent(opening.binding) else { return false }
        let placed = panel.frame.width > 0 && panel.frame.height > 0 && windowMatches(opening, in: panel) && matches(opening)
        guard isCurrent(opening.binding) else { return false }
        guard placed else {
            diagLog.debug("show refused: placement no longer matches the display and Space")
            panel.hide()
            return false
        }
        phase = .armed(opening)
        return true
    }

    func closed() {
        phase = nil
    }

    private func environmentChanged(_ panel: ThawBarPanel) {
        guard let phase else { return }
        let opening = phase.opening
        if opening.started.duration(to: environment.now()) >= .seconds(1) {
            diagLog.debug("hide: Space or display changed after opening cutoff")
            panel.hide()
        } else if (armedBinding != nil && !windowMatches(opening, in: panel)) || !matches(opening) {
            diagLog.debug("hide: display or Space changed during opening")
            panel.hide()
        }
    }

    private func windowDisplayChanged(_ panel: ThawBarPanel) {
        guard case let .armed(opening) = phase, !windowMatches(opening, in: panel) else { return }
        diagLog.debug("hide: panel left its display")
        panel.hide()
    }

    private func settled(_ panel: ThawBarPanel) {
        guard case let .armed(opening) = phase else { return }
        if !windowMatches(opening, in: panel) || !matches(opening) {
            diagLog.debug("hide: settled display or Space no longer matches")
            panel.hide()
        }
    }

    private func windowMatches(_ opening: Opening, in panel: ThawBarPanel) -> Bool {
        environment.windowDisplay(panel) == opening.binding.displayID
    }

    private func matches(_ opening: Opening) -> Bool {
        let id = opening.binding.displayID
        guard let screen = environment.attachedScreen(id) else { return false }
        return environment.displayContext(id, screen) == opening.display && environment.space(on: id) == opening.space
    }
}
