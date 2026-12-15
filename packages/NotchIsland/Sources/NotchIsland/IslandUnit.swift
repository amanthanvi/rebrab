//
//  IslandUnit.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// One screen's Island: its tracking window, its panel, its tray machine. Drawing is in
/// IslandUnit+Drawing.swift.
@MainActor
final class IslandUnit {
    private(set) var screen: IslandScreen
    unowned let controller: IslandController
    let model: IslandModel
    var machine: TrayMachine {
        didSet {
            // The HUDs' admission counts .opening as open, which changes no IslandState (S10).
            if machine.phase != oldValue.phase { controller.trayPhaseChanged() }
        }
    }
    let tracking: NotchTrackingWindow
    var panel: IslandPanel?
    private(set) var visibility = IslandVisibility.shown
    private(set) var pointerInside = false
    private(set) var hasCompact = false
    private(set) var hasBanner = false
    private(set) var timerTask: Task<Void, Never>?
    /// The deadline the timer is armed for, so an unchanged deadline is never re-armed.
    private(set) var armedDeadline: ContinuousClock.Instant?
    /// Identifies the order-in until a show grows to its target or a retract closes the panel.
    var firstShowOrderIn: UUID?
    var lastFirstShowContent: [ModuleID]?
    var transitionTask: Task<Void, Never>?
    private(set) var pointerTask: Task<Void, Never>?
    /// Whether the open tray was opened on purpose and so takes the keyboard.
    private(set) var wantsKeyboard = false
    var appliedState = IslandState.collapsed
    /// The body frame the applied state calls for, set at once; the drawn body follows it
    /// a frame later, animated.
    var appliedBody: CGRect
    /// The body's rects that reveals must ignore: they grow at once and shrink only once the
    /// drawn body has retracted, so a click on the shrinking body never reaches a reveal.
    var excludedPieces: [CGRect] = []
    /// The open body's neck within the bar, nil while compact or collapsed.
    var appliedNeck: CGRect?
    /// Whether the pointer was in the drawn left ear at the last check, so entering it re-reads
    /// the menu frame once per entry.
    var pointerInLeftEar = false
    /// Whether this unit has drawn an arbitration yet; a refresh pass that ended early leaves it false.
    private(set) var hasAppliedArbitration = false
    /// Whether the pointer itself moved since the last settle (a mouse move, or an entry or exit
    /// of the Island's areas), as opposed to the Island's areas changing under it.
    var pointerMoved = false
    /// The page the tray opens on next, for a module's own shortcut; consumed by that open.
    var requestedPage: ModuleID?

    init(screen: IslandScreen, controller: IslandController) {
        self.screen = screen
        self.controller = controller
        self.model = IslandModel(content: controller.content, notch: screen.metrics.notch, barHeight: screen.barHeight)
        model.isCapsule = screen.isCapsule
        model.displayID = screen.displayID
        model.drawsGlass = controller.feel.drawsGlass
        self.machine = TrayMachine(settings: controller.traySettings)
        self.tracking = NotchTrackingWindow(
            frame: IslandGeometry.trackingFrame(screen.metrics),
            accessibilityLabel: controller.content.accessibilityLabel
        )
        self.appliedBody = screen.metrics.notch
        preparePanelModel()
        tracking.onPointer = { [weak self] _ in self?.recheckPointer() }
        tracking.onPointerEvent = { [weak self] in self?.notePointerMotion() }
        tracking.onClick = { [weak self] in self?.handle(.clicked) }
        tracking.onPress = { [weak self] in self?.press() ?? false }
        tracking.onDrag = { [weak self] drag in self?.drag(drag) ?? false }
        tracking.acceptsDrags = controller.acceptsDrops()
        tracking.drawsPill = screen.isCapsule
        // A capsule's pill orders in once its first visibility check says the bar is shown.
        if !screen.isCapsule {
            tracking.orderFrontRegardless()
        }
    }

    func update(screen: IslandScreen) {
        model.displayID = screen.displayID
        guard screen.metrics != self.screen.metrics || screen.screen != self.screen.screen
            || screen.barHeight != self.screen.barHeight || screen.capsuleRoom != self.screen.capsuleRoom
        else { return }
        let wasCapsule = self.screen.isCapsule
        self.screen = screen
        model.notch = screen.metrics.notch
        model.barHeight = screen.barHeight
        model.isCapsule = screen.isCapsule
        if wasCapsule != screen.isCapsule {
            // The display changed kind: the tracking window draws the pill, or stays clear over a notch.
            tracking.drawsPill = screen.isCapsule
            if screen.isCapsule {
                syncCapsuleTracking()
            } else if !tracking.isVisible {
                tracking.orderFrontRegardless()
            }
        }
        tracking.setFrame(IslandGeometry.trackingFrame(screen.metrics), display: false)
        apply()
    }

    func tearDown() {
        // A display removed mid-show ends its show, so the glue's markers don't outlive it.
        endFirstShow()
        timerTask?.cancel()
        transitionTask?.cancel()
        pointerTask?.cancel()
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        // Closed, not only ordered out: an unclosed window stayed alive in the app's process (#326). No unit is used again
        // after its teardown; the controller drops it.
        tracking.close()
    }

    /// Whether the open tray was opened on purpose, so only Escape, a click elsewhere or
    /// something else opening closes it.
    var isDeliberatelyOpen: Bool {
        wantsKeyboard && machine.isOpen
    }

    /// Whether a screen point is over the Island: its tracking window or the drawn body.
    func contains(_ location: CGPoint) -> Bool {
        var region = tracking.frame
        region.size.height += 1
        if tracking.isVisible || !screen.isCapsule, region.contains(location) {
            return true
        }
        guard let panel, panel.isVisible else { return false }
        if panel.childWindows?.contains(where: { $0.isVisible && $0.frame.contains(location) }) == true {
            return true
        }
        return panel.hostingView.bodyContains(panel.convertPoint(fromScreen: location), slack: 1)
    }

    /// Re-reads whether a running module accepts drops; the Island takes drags only then.
    func refreshDrops() {
        let accepts = controller.acceptsDrops()
        tracking.acceptsDrags = accepts
        panel?.acceptsDrags = accepts
        if !accepts, machine.isDragging {
            handle(.dragExited)
        }
    }

    /// What reveals ignore here: the tracking window (the notch, or the capsule's pill), the
    /// reserved right ear whether or not anything draws in it, and the drawn body.
    var excludedRects: [CGRect] {
        // An ordered-out pill takes nothing from the bar.
        var rects = screen.isCapsule && !tracking.isVisible ? [] : [tracking.frame]
        if !screen.isCapsule {
            rects.append(IslandGeometry.reservedRightEar(screen.metrics, earWidth: controller.earWidth))
        }
        return rects + excludedPieces
    }

    // MARK: Inputs

    func update(arbitration: Arbitration) {
        hasAppliedArbitration = true
        let id = screen.surfaceID
        model.leading = arbitration.activities(in: .leading, on: id).first
        model.trailing = arbitration.activities(in: .trailing, on: id).first
        model.banner = arbitration.activities(in: .overlay, on: id).first
        model.center = arbitration.activities(in: .center, on: id).first
        hasCompact = model.leading != nil || model.trailing != nil || model.center != nil
        // Something to preview while the pointer rests: a live activity (NS-SURF-018) that
        // isn't the shell's own.
        machine.canPreview = model.previewed.map(controller.content.previewable) ?? false
        hasBanner = model.banner != nil
        apply()
    }

    func refreshVisibility() {
        // A screen change can still move the window; put it back over the notch.
        let trackingFrame = IslandGeometry.trackingFrame(screen.metrics)
        if tracking.frame != trackingFrame {
            tracking.setFrame(trackingFrame, display: false)
        }
        let latest = controller.visibility(screen.screen)
        // The read may have stopped the controller, removed this Island or asked for another
        // refresh; then this Island does nothing more.
        guard controller.continuesRefresh, controller.units[screen.displayID] === self else { return }
        guard latest != visibility || (screen.isCapsule && tracking.isVisible != (latest == .shown)) else { return }
        visibility = latest
        syncCapsuleTracking()
        // Through handle, like every change to the machine, so a closing tray gives the
        // keyboard back.
        if latest == .hidden {
            handle(.forceClose)
            // The bar is gone, as in a full-screen Space: the Island goes at once, no retract.
            if panel != nil {
                closePanelNow()
            }
        } else {
            apply()
        }
    }

    /// Whether the pointer is over the Island now: the notch or the drawn body, read from where
    /// the pointer is rather than from the order entries and exits arrived in. A panel ordered
    /// in under a pointer that doesn't move takes it from the tracking window with an exit and
    /// gives no entry of its own, which counting events would read as the pointer leaving.
    var isPointerInside: Bool {
        // A module's child window (Quick Look, a share popover) holds the tray open wherever the
        // pointer is, until it closes.
        contains(controller.pointerLocation()) || hasVisibleChildWindow
    }

    /// Looks again at where the pointer is, after any entry, exit or move. Nothing is scheduled
    /// unless the answer changed or a settle is already pending, so the local monitor's stream
    /// of moves costs nothing.
    func recheckPointer() {
        noteLeftEarEntry()
        guard isPointerInside != pointerInside || pointerTask != nil else { return }
        pointerTask?.cancel()
        // Leaving the tracking window for the panel sends an exit then an entry; deciding a
        // turn later sees only where the pointer ended up.
        pointerTask = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            pointerTask = nil
            settlePointer()
        }
    }

    func handle(_ event: TrayMachine.Event) {
        if event == .clicked || event.opensOnPurpose || event == .dragEntered {
            refreshVisibility()
            guard visibility != .hidden else { return }
        }
        var next = machine
        next.handle(event, now: .now)
        // Something above the tray, such as Quick Search, is showing: nothing opens meanwhile.
        if next.isOpen, !machine.isOpen, controller.isOpeningBlocked() {
            return
        }
        let opensDeliberately = (event == .clicked || event.opensOnPurpose) && next.isOpen && !machine.isOpen
        machine = next
        if opensDeliberately {
            wantsKeyboard = true
        } else if !machine.isOpen {
            wantsKeyboard = false
        }
        scheduleTimer()
        apply()
        syncKeyboard(opened: opensDeliberately)
    }

    /// A tray opened on purpose takes the keyboard as it opens, so Escape closes it; see
    /// IslandPanel. Only that transition takes it, and closing gives it back at once.
    private func syncKeyboard(opened: Bool) {
        guard let panel else { return }
        if wantsKeyboard, machine.isOpen {
            if opened {
                panel.takeKeyboard()
            }
        } else {
            panel.releaseKeyboard()
        }
    }

    /// The accessibility button: opens or closes the tray whatever "Open with a click" says.
    /// Returns whether it did anything, which it doesn't while the Island is hidden or
    /// something above the tray is showing.
    func press() -> Bool {
        let wasOpen = machine.isOpen
        handle(wasOpen ? .forceClose : .requestOpen)
        return machine.isOpen != wasOpen
    }

    private func settlePointer() {
        let moved = pointerMoved
        pointerMoved = false
        let inside = isPointerInside
        guard inside != pointerInside else { return }
        pointerInside = inside
        if inside {
            // The bar may have come back since the last check, as when the pointer
            // reveals an auto-hidden or full-screen bar.
            refreshVisibility()
            if visibility != .hidden {
                controller.feel.pointerEntered(moved: moved, dragging: machine.isDragging)
                handle(.pointerEntered)
                return
            }
        } else {
            handle(.pointerExited)
            return
        }
        scheduleTimer()
        apply()
    }

    /// Arms the one timer for the machine's deadline. An unchanged deadline keeps the timer it
    /// has, and one that has fired isn't armed again, so a deadline the machine left in place
    /// can never spin the main actor.
    private func scheduleTimer() {
        let deadline = machine.deadline
        guard deadline != armedDeadline else { return }
        timerTask?.cancel()
        timerTask = nil
        armedDeadline = deadline
        guard let deadline else { return }
        timerTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            timerFired()
        }
    }

    /// The timer reached its deadline. It is disarmed first, so a fire that came early, which
    /// leaves the deadline in the future, arms again for the time that remains.
    func timerFired() {
        timerTask = nil
        armedDeadline = nil
        handle(.timerFired)
    }

    func makePanel() -> IslandPanel {
        let panel = IslandPanel(model: model)
        panel.onPointer = { [weak self] _ in self?.recheckPointer() }
        panel.onPointerEvent = { [weak self] in self?.notePointerMotion() }
        panel.onDrag = { [weak self] drag in self?.drag(drag) ?? false }
        panel.acceptsDrags = controller.acceptsDrops()
        panel.hoverRects = { [weak self] in self?.drawnRects ?? [] }
        panel.onCancel = { [weak self] in
            // Escape closes a child window first (Quick Look, a share popover), never the tray under it.
            guard let self, !hasVisibleChildWindow else { return }
            handle(.forceClose)
        }
        panel.onChildWindowsChange = { [weak self] in self?.recheckPointer() }
        self.panel = panel
        return panel
    }
}
