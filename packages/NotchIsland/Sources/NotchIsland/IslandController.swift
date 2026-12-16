//
//  IslandController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// Runs one Island per notched screen (ADR 0016 §1).
///
/// While nothing is live and the tray is closed, the Island panel is ordered out and only
/// the notch-rect tracking window exists. The controller never polls: it reacts to its
/// tracking areas, a local event monitor (for when Rebrab is the active app), the glue's
/// rechecks after Space and screen changes, and one timer for the tray's delays.
@MainActor
public final class IslandController {
    /// The screens to draw on, re-read on `refreshScreens()`.
    public var screens: () -> [IslandScreen]
    /// Whether the system bar lets the Island draw on a screen.
    public var visibility: (NSScreen) -> IslandVisibility
    /// The rects hover, click and scroll reveals must ignore, in AppKit coordinates,
    /// sent whenever they change.
    public var onExcludedRectsChange: (([CGRect]) -> Void)?
    /// Called after any Island's state changes, for diagnostics.
    public var onStateChange: ((CGDirectDisplayID, IslandState) -> Void)?
    /// A page can change without the tray closing. A display transition also invalidates visibility.
    public var onVisibleContentChange: (() -> Void)?

    public var traySettings: TrayMachine.Settings {
        didSet {
            for unit in units.values {
                unit.machine.settings = traySettings
            }
        }
    }

    /// Whether a running module takes files dropped on the notch; a drag opens the
    /// tray only then.
    public var acceptsDrops: () -> Bool = { false }

    /// Whether something that sits above the tray, such as Quick Search or the Rebrab Bar,
    /// is showing; the tray doesn't open meanwhile.
    public var isOpeningBlocked: () -> Bool = { false }

    /// The frontmost app's menus on a screen, settled, or nil when unknown. The left ear
    /// draws only when they end left of it; nil never makes room.
    public var applicationMenuFrame: (NSScreen) -> CGRect? = { _ in nil }

    /// The left edge of the first status item right of the notch on a screen, or nil when
    /// unknown. The drawn right ear stops short of it, so it never covers an item.
    public var firstItemMinX: (NSScreen) -> CGFloat? = { _ in nil }

    /// Chosen capsule displays still waiting for room after a crowded menu frame.
    public var waitingCapsuleScreens: () -> [NSScreen] = { [] }

    /// Asks the glue to re-read the menu frame when an ear is entered, or on the click and
    /// 60 s backstops for ears and capsules (ADR 0016 §1).
    public var onMenuFrameRecheck: ((NSScreen) -> Void)?
    /// Called when the Surfaces the arbiter places on change: a screen came or went, or a
    /// left ear started or stopped fitting.
    public var onSurfacesChange: (() -> Void)?
    /// Called whenever a tray's phase changes, `.opening` included.
    public var onTrayPhaseChange: (() -> Void)?

    /// Reports a panel's order-in ID and the modules about to draw, including replacements
    /// before the transition ends. The glue uses these callbacks for safe mode.
    public var onPanelWillShow: ((UUID, [ModuleID]) -> Void)?
    /// Reports the same order-in ID once its transition ends.
    public var onPanelDidShow: ((UUID) -> Void)?

    /// Each ear's width (a setting); the right ear's reserved rect follows it.
    /// The body's appearance (NS-SURF-012) and the hover haptic (NS-SURF-024).
    public private(set) lazy var feel = makeFeel()

    public var earWidth: CGFloat = IslandMetrics.defaultEarWidth {
        didSet {
            guard earWidth != oldValue else { return }
            units.values.forEach { $0.apply() }
            publishExcludedRects()
            publishSurfacesIfChanged()
        }
    }

    public var content: IslandContent {
        didSet { units.values.forEach { $0.model.content = content } }
    }

    /// Where the pointer is, in AppKit's global coordinates; tests put it where they need it.
    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }

    /// How a transition waits: a frame before the body grows, then the animation's length.
    /// Tests step it by hand, so no test depends on how fast the runner is or on Reduce Motion.
    var transitionSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    var units: [CGDirectDisplayID: IslandUnit] = [:]
    private(set) var arbitration = Arbitration.empty
    private(set) var localMonitor: Any?
    var recheckTask: Task<Void, Never>?
    private(set) var escapeMonitors: [Any] = []
    private(set) var clickMonitors: [Any] = []
    private var lastExcludedRects: [CGRect] = []
    var lastSurfaces: [SurfaceSlots] = []
    var hudState = IslandHUDState()
    private var isRefreshingScreens = false
    private(set) var needsAnotherRefresh = false
    /// The 60 s refresh and click monitors used while an ear or capsule depends on the menu frame.
    var leftEarRefreshTask: Task<Void, Never>?
    var leftEarClickMonitors: [Any] = []
    var leftEarClickTask: Task<Void, Never>?
    public private(set) var isRunning = false

    public init(
        content: IslandContent,
        traySettings: TrayMachine.Settings,
        screens: @escaping () -> [IslandScreen],
        visibility: @escaping (NSScreen) -> IslandVisibility
    ) {
        self.content = content
        self.traySettings = traySettings
        self.screens = screens
        self.visibility = visibility
    }

    /// The Surfaces the arbiter places activities on, one per notched screen.
    /// The notch offers its left ear only while the settled menu frame leaves room for it.
    public var surfaces: [SurfaceSlots] {
        units.values.sorted { $0.screen.displayID < $1.screen.displayID }.map { unit in
            unit.screen.isCapsule
                ? SurfaceSlots.capsule(id: unit.screen.surfaceID)
                : SurfaceSlots.notch(id: unit.screen.surfaceID, leadingEarAvailable: unit.leftEarFits)
        }
    }

    /// The rects reveals ignore and the descender keeps clear of, in AppKit coordinates: each
    /// Island's tracking window, its reserved right ear and its drawn body.
    public var excludedRects: [CGRect] {
        lastExcludedRects
    }

    /// Each Island's state, by display.
    public var states: [CGDirectDisplayID: IslandState] {
        units.mapValues(\.appliedState)
    }

    /// Creates the tracking windows. Nothing else is created until something shows.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        refreshScreens()
        // A callback during the first refresh may have stopped the controller.
        guard isRunning else { return }
        // Global monitors don't fire while Rebrab is active; this covers that case.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.pointerDidMove()
            return event
        }
    }

    /// Closes every window and forgets every Island.
    public func stop() {
        guard isRunning else { return }
        isRunning = false
        needsAnotherRefresh = false
        recheckTask?.cancel()
        recheckTask = nil
        hudState.recheckPending = false
        removeEscapeMonitors()
        removeClickMonitors()
        stopLeftEarRefresh()
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        localMonitor = nil
        for unit in units.values {
            unit.tearDown()
        }
        units.removeAll()
        publishExcludedRects()
        lastSurfaces = []
    }

    /// Re-reads the notched screens after a display change.
    ///
    /// Safe to call from inside itself, as a visibility or menu-frame callback may: the inner call
    /// only asks for one more pass, which runs once the current one has finished.
    public func refreshScreens() {
        guard isRunning else { return }
        guard !isRefreshingScreens else {
            needsAnotherRefresh = true
            return
        }
        isRefreshingScreens = true
        defer { isRefreshingScreens = false }
        repeat {
            needsAnotherRefresh = false
            refreshScreensOnce()
        } while needsAnotherRefresh && isRunning
    }

    /// The glue's settled menu frame, or the status items beside the notch, changed: each Island
    /// redraws its ears, and the arbiter hears if a left ear started or stopped fitting.
    public func earInputsDidChange() {
        units.values.forEach { $0.apply() }
        publishSurfacesIfChanged()
    }

    /// Shows the arbiter's latest answer.
    public func update(arbitration: Arbitration) {
        self.arbitration = arbitration
        for unit in units.values {
            unit.update(arbitration: arbitration)
        }
    }

    /// Closes the open tray on a screen, or on every screen, as when Quick Search or the Rebrab
    /// Bar opens there.
    public func closeTray(on screen: NSScreen? = nil) {
        for unit in units.values where screen == nil || unit.screen.screen == screen {
            unit.handle(.forceClose)
        }
    }

    /// Opens the tray on the screen with the pointer, or the first notched screen.
    public func openTray() {
        pointerUnit?.handle(.requestOpen)
    }

    /// Re-reads `acceptsDrops`, after modules start or stop; the Island takes drags only while
    /// one accepts them.
    public func refreshDrops() {
        units.values.forEach { $0.refreshDrops() }
    }

    /// The right ear's reserved rect on a notched display, or nil where the Island draws no notch.
    public func reservedRightEar(on displayID: CGDirectDisplayID) -> CGRect? {
        guard let unit = units[displayID], !unit.screen.isCapsule else { return nil }
        return IslandGeometry.reservedRightEar(unit.screen.metrics, earWidth: earWidth)
    }

    /// Every notched display's reserved right ear, by display.
    public var reservedRightEars: [CGRect] {
        units.keys.sorted().compactMap { reservedRightEar(on: $0) }
    }

    /// One screen's Island, for tests.
    func unit(for displayID: CGDirectDisplayID) -> IslandUnit? {
        units[displayID]
    }

    // MARK: Internal

    var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func recheckPointer() {
        for unit in units.values {
            unit.recheckPointer()
        }
    }

    func unitDidChangeState(_ unit: IslandUnit) {
        publishExcludedRects()
        updateEscapeMonitors()
        updateClickMonitors()
        updateLeftEarRefresh()
        onStateChange?(unit.screen.displayID, unit.appliedState)
    }

    /// Closes each tray opened on purpose that the pointer isn't over, as a click elsewhere does.
    func closeDeliberateTrays(awayFrom location: CGPoint) {
        // A tray with any visible child window (Quick Look, a share popover) stays, whether the
        // click lands in that window or beside it: a click beside it closes that window first.
        for unit in units.values where unit.isDeliberatelyOpen && !unit.contains(location) && !unit.hasVisibleChildWindow {
            unit.handle(.forceClose)
        }
    }

    /// A tray opened on purpose stays open until Escape, a click elsewhere or something else
    /// opening. These monitors hear that click and exist only while such a tray is open; mouse
    /// monitors need no permission.
    func updateClickMonitors() {
        let anyDeliberate = units.values.contains(where: \.isDeliberatelyOpen)
        if anyDeliberate, clickMonitors.isEmpty {
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
                Task { @MainActor in self?.closeDeliberateTrays(awayFrom: NSEvent.mouseLocation) }
            }) {
                clickMonitors.append(global)
            }
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                self?.closeDeliberateTrays(awayFrom: NSEvent.mouseLocation)
                return event
            }) {
                clickMonitors.append(local)
            }
        } else if !anyDeliberate {
            removeClickMonitors()
        }
    }

    private func removeClickMonitors() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors.removeAll()
    }

    /// Escape closes an open tray while Rebrab gets the key: a tray opened on purpose holds the
    /// keyboard (see IslandPanel), and Rebrab's own windows pass Escape here too. There is no
    /// global key monitor, which would need Input Monitoring, so Escape typed in another app
    /// doesn't reach a tray the pointer opened; moving away or clicking elsewhere closes that.
    func updateEscapeMonitors() {
        let anyOpen = units.values.contains { $0.machine.isOpen }
        if anyOpen, escapeMonitors.isEmpty {
            if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53 { return escapePressed(event) }
                noteKeyboardInput(in: event.window)
                return event
            }) {
                escapeMonitors.append(local)
            }
        } else if !anyOpen {
            removeEscapeMonitors()
        }
    }

    /// Escape closes the open trays, unless a tray has a visible child window (Quick Look, a share
    /// popover or any other window a module attaches): then the Escape is that window's, and the
    /// tray under it stays. A key child gets it from AppKit as usual. One that isn't key, while the
    /// tray holds the keyboard, gets it from here, made key first where it can be, and the tray
    /// never sees it. Returns the event for AppKit to deliver on, or nil once it went to a child.
    func escapePressed(_ event: NSEvent) -> NSEvent? {
        let children = units.values.flatMap(\.visibleChildWindows)
        guard let child = children.last else {
            closeTray()
            return event
        }
        guard !children.contains(where: \.isKeyWindow) else { return event }
        if child.canBecomeKey {
            child.makeKey()
        }
        child.sendEvent(event)
        return nil
    }

    private func removeEscapeMonitors() {
        for monitor in escapeMonitors {
            NSEvent.removeMonitor(monitor)
        }
        escapeMonitors.removeAll()
    }

    func publishExcludedRects() {
        let rects = units.values.sorted { $0.screen.displayID < $1.screen.displayID }.flatMap(\.excludedRects)
        guard rects != lastExcludedRects else { return }
        lastExcludedRects = rects
        onExcludedRectsChange?(rects)
    }
}

public extension IslandController {
    /// Shows the pointer's screen's preview with no pointer, for Debug's
    /// `-RebrabNotchPreviewOnStart`.
    func showPreview() {
        pointerUnit?.handle(.requestPreview)
    }
}
