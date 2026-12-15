//
//  IslandWindows.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// The window level shared with the Rebrab Bar, below Rebrab's tooltips at mainMenu + 2.
let islandWindowLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)

/// Shows on every Space, stays put in Mission Control and joins full-screen Spaces,
/// where the shell itself decides to draw nothing.
let islandCollectionBehavior: NSWindow.CollectionBehavior = [
    .canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle,
]

/// Hover reporting that also works while the user drags something over the Island.
let islandTrackingOptions: NSTrackingArea.Options = [
    .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag,
]

// MARK: - NotchTrackingWindow

/// A transparent, nonactivating window over the notch rect only.
///
/// No menu, menu bar item or window can sit in the notch, so taking the pointer there
/// costs nothing anywhere else. Its tracking area reports hover even while another app is
/// active; there is no global mouse monitor. It takes file and URL drags so a drag can open
/// the tray for a module that accepts drops, and it is the tray's accessibility button.
final class NotchTrackingWindow: NSPanel {
    var onPointer: ((Bool) -> Void)?
    /// A real entry or exit of the pointer, as opposed to a check after the areas changed.
    var onPointerEvent: (() -> Void)?
    var onClick: (() -> Void)?
    /// The accessibility button's press: opens or closes the tray whatever "Open with a click"
    /// says, and returns whether it did.
    var onPress: (() -> Bool)?
    /// Returns whether the drag opened the tray, so the drag is shown as welcome.
    var onDrag: ((IslandDrag) -> Bool)?

    /// Takes file and URL drags only while a running module accepts drops; otherwise a drag
    /// over the notch is nothing to the Island.
    var acceptsDrags = false {
        didSet {
            guard acceptsDrags != oldValue, let view = contentView else { return }
            if acceptsDrags {
                view.registerForDraggedTypes(islandDraggedTypes)
            } else {
                view.unregisterDraggedTypes()
            }
        }
    }

    /// The Floating Capsule's idle pill is this window, drawn black; over a notch it stays clear.
    var drawsPill = false {
        didSet {
            guard drawsPill != oldValue else { return }
            contentView?.needsDisplay = true
        }
    }

    init(frame: CGRect, accessibilityLabel: String) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // IslandUnit.tearDown closes it while the unit still holds it.
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        canHide = false
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        level = islandWindowLevel
        collectionBehavior = islandCollectionBehavior
        // A clear window ignores the pointer unless told otherwise; this one must take it.
        ignoresMouseEvents = false
        let view = TrackingView(frame: CGRect(origin: .zero, size: frame.size))
        view.owner = self
        view.autoresizingMask = [.width, .height]
        view.setAccessibilityLabel(accessibilityLabel)
        contentView = view
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    /// AppKit moves windows that sit in the menu bar's band out of it, as when the bar
    /// starts auto-hiding; this window belongs over the notch, so it stays put.
    override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
        frameRect
    }

    func setAccessibilityName(_ label: String) {
        contentView?.setAccessibilityLabel(label)
    }

    private final class TrackingView: NSView {
        weak var owner: NotchTrackingWindow?

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func draw(_: NSRect) {
            guard owner?.drawsPill == true else { return }
            NSColor.black.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas {
                removeTrackingArea(area)
            }
            addTrackingArea(NSTrackingArea(rect: .zero, options: islandTrackingOptions, owner: self))
        }

        override func mouseEntered(with _: NSEvent) {
            owner?.onPointerEvent?()
            owner?.onPointer?(true)
        }

        override func mouseExited(with _: NSEvent) {
            owner?.onPointerEvent?()
            owner?.onPointer?(false)
        }

        override func mouseDown(with _: NSEvent) {
            owner?.onClick?()
        }

        override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
            true
        }

        override func accessibilityPerformPress() -> Bool {
            owner?.onPress?() ?? false
        }

        // The drag pasteboard is never read here; the module that takes the drop reads it. A drag
        // out of a tray (its tiles) passing over the notch is the tray's own, not one to take.
        override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
            guard !Self.isTrayDrag(info) else { return [] }
            return owner?.onDrag?(.entered) == true ? .copy : []
        }

        private static func isTrayDrag(_ info: NSDraggingInfo) -> Bool {
            (info.draggingSource as? NSView)?.window is IslandPanel
        }

        override func draggingExited(_ info: NSDraggingInfo?) {
            guard !(info.map(Self.isTrayDrag) ?? false) else { return }
            _ = owner?.onDrag?(.exited)
        }

        override func draggingEnded(_ info: NSDraggingInfo) {
            guard !Self.isTrayDrag(info) else { return }
            _ = owner?.onDrag?(.ended)
        }

        override func performDragOperation(_: NSDraggingInfo) -> Bool {
            false
        }
    }
}

// MARK: - IslandPanel

/// The Island itself: a borderless, nonactivating panel that is ordered out whenever nothing
/// shows. Its mouse handling is left at the default, so the window server passes clicks on its
/// transparent pixels to whatever is below; the drawn body alone takes them.
final class IslandPanel: NSPanel {
    var onPointerEvent: (() -> Void)? {
        didSet { hosting.onPointerEvent = onPointerEvent }
    }

    var onPointer: ((Bool) -> Void)? {
        didSet { hosting.onPointer = onPointer }
    }

    var onDrag: ((IslandDrag) -> Bool)? {
        didSet { hosting.onDrag = onDrag }
    }

    var acceptsDrags: Bool {
        get { hosting.acceptsDrags }
        set { hosting.acceptsDrags = newValue }
    }

    /// Escape on the key panel.
    var onCancel: (() -> Void)?
    /// A child window (Quick Look, a share popover) came or went.
    var onChildWindowsChange: (() -> Void)?

    /// Watches the child windows while there are any: one ordered out without being closed
    /// (Quick Look's close button orders it out, and AppKit may drop it from `childWindows` without
    /// telling) is detached, so the tray looks again at where the pointer is. It runs only while a
    /// child is attached, twice a second, and stops with the last one.
    private var childWatch: Task<Void, Never>?
    private var watchedChildren = 0

    /// Whether the panel is polling its children, which it does only while any is attached.
    var isWatchingChildren: Bool {
        childWatch != nil
    }

    override func addChildWindow(_ child: NSWindow, ordered place: NSWindow.OrderingMode) {
        super.addChildWindow(child, ordered: place)
        watchedChildren = childWindows?.count ?? 0
        if childWatch == nil {
            childWatch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, let self else { return }
                    if !checkChildren() { return }
                }
            }
        }
        onChildWindowsChange?()
    }

    override func removeChildWindow(_ child: NSWindow) {
        super.removeChildWindow(child)
        watchedChildren = childWindows?.count ?? 0
        onChildWindowsChange?()
    }

    /// Detaches children no longer shown and tells the unit if any went, even through AppKit.
    /// Returns whether a child is still attached to watch.
    private func checkChildren() -> Bool {
        for child in childWindows ?? [] where !child.isVisible {
            removeChildWindow(child)
        }
        let count = childWindows?.count ?? 0
        if count != watchedChildren {
            watchedChildren = count
            onChildWindowsChange?()
        }
        guard count > 0 else {
            childWatch = nil
            return false
        }
        return true
    }

    override func close() {
        childWatch?.cancel()
        childWatch = nil
        super.close()
    }

    /// Whether the panel may take the keyboard: only for a tray opened deliberately, by a click,
    /// the accessibility button or a shortcut, so Escape closes it. A tray the pointer opened
    /// in passing never takes keys meant for the app in front. Taking keys doesn't activate
    /// Rebrab, because the panel is nonactivating.
    private(set) var takesKeyboard = false

    /// Takes the keyboard, once, as a tray opens on purpose. Later events never take it back
    /// from the app in front.
    func takeKeyboard() {
        guard !takesKeyboard else { return }
        takesKeyboard = true
        if isVisible {
            makeKey()
        }
    }

    /// Gives the keyboard back without resignKey, which leaves no window key. Ordering the panel
    /// out hands key to the window that had it; ordering it straight back in, now unable to
    /// become key, keeps it shown, so a closing tray retracts as it does when the pointer opened
    /// it, and a live compact or banner activity stays.
    func releaseKeyboard() {
        guard takesKeyboard else { return }
        takesKeyboard = false
        guard isKeyWindow else { return }
        orderOut(nil)
        orderFrontRegardless()
    }

    private let hosting: IslandHostingView

    init(model: IslandModel) {
        // Only place() sizes the panel. With its default sizing options the hosting view would
        // resize the panel it fills after each layout pass too, and the two can fail to agree:
        // AppKit then gives up its constraint pass and the app crashes (as the M1 gate found in
        // the HUD).
        hosting = IslandHostingView(rootView: IslandView(model: model)).leavingSizeToItsWindow()
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
        // The unit drops its reference once the panel closes; AppKit must not release it too.
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        canHide = false
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        level = islandWindowLevel
        collectionBehavior = islandCollectionBehavior
        hosting.model = model
        // The hosting view sits inside a plain view that is the content view: a hosting view
        // that isn't its window's content view never resizes the window, whatever its sizing
        // options say (the M1 gate's HUD fix).
        let content = IslandPanelContent(frame: .zero)
        hosting.autoresizingMask = [.width, .height]
        content.addSubview(hosting)
        contentView = content
    }

    override var canBecomeKey: Bool {
        takesKeyboard
    }

    override func cancelOperation(_: Any?) {
        onCancel?()
    }

    override var canBecomeMain: Bool {
        false
    }

    /// AppKit moves windows that sit in the menu bar's band out of it, as when the bar
    /// starts auto-hiding; this window belongs at the notch, so it stays put.
    override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
        frameRect
    }

    /// Moves the panel. Only called while the body is at its smaller size, so the window
    /// is never resized mid-animation.
    /// The frame is made integral, so the window server never rounds it to something else.
    func place(_ frame: CGRect) {
        let frame = frame.integral
        guard frame != self.frame else { return }
        setFrame(frame, display: false, animate: false)
        hosting.frame = CGRect(origin: .zero, size: frame.size)
        refreshHover()
    }

    /// Where hover is tracked, as screen rects; see IslandHostingView.hoverRects.
    var hoverRects: () -> [CGRect] = { [] } {
        didSet {
            hosting.hoverRects = { [weak self] in
                guard let self else { return [] }
                let origin = frame.origin
                return hoverRects().map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
            }
            refreshHover()
        }
    }

    /// A module's child window (Quick Look) closed; its owner reaches the panel, not the hosting
    /// view, so the panel passes it on.
    @objc func islandRecheckPointer(_ sender: Any?) {
        hosting.islandRecheckPointer(sender)
    }

    /// Re-reads the hover rects, after the body's shape or the panel's frame changed.
    func refreshHover() {
        hosting.updateTrackingAreas()
    }

    /// The hosting view, for tests.
    var hostingView: IslandHostingView {
        hosting
    }
}

/// The Island panel's content view: a plain view the hosting view fills. It takes no clicks of
/// its own, so a click beside the drawn body still finds no view, as before.
final class IslandPanelContent: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
