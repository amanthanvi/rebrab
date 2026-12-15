//
//  ItemHints.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Type an item's hint letter after the shortcut to open it as if clicked, or walk the row with the
/// arrow keys and press Return (ItemHintNavigation). Concealed frames are stale, so reveal the
/// section or use search for those items.
@MainActor
final class ItemHints {
    /// Home row first, so the most common letters are the easiest to type.
    private static let letters = Array("asdfghjklqwertyuiopzxcvbnm")
    private static let hintHeight: CGFloat = 22

    private weak var appState: AppState?
    private var panel: HintPanel?
    private let diagLog = DiagLog(category: "ItemHints")

    /// Where sleep, a session switch and the screen locking are heard (SystemSessionEnd), and what opens a chosen item:
    /// the app's click unless a test gives its own. Tests pass their own centers, so their posts reach no other observer.
    private let workspaceCenter: NotificationCenter
    private let distributedCenter: NotificationCenter
    private let openOverride: (@MainActor (MenuBarItem, CGDirectDisplayID) -> Void)?
    /// Up only while the hints are: each one closes them and opens nothing.
    private var endObservations: [SystemSessionEnd.Observation] = []

    init(
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributedCenter: NotificationCenter = DistributedNotificationCenter.default(),
        open: (@MainActor (MenuBarItem, CGDirectDisplayID) -> Void)? = nil
    ) {
        self.workspaceCenter = workspaceCenter
        self.distributedCenter = distributedCenter
        openOverride = open
    }

    func performSetup(with appState: AppState) {
        self.appState = appState
    }

    var isShowing: Bool {
        panel != nil
    }

    func toggle() {
        if isShowing {
            close()
        } else {
            show()
        }
    }

    func close() {
        endObservations.forEach { $0.cancel() }
        endObservations = []
        guard let panel else { return }
        self.panel = nil
        panel.unregisterAsMenuBarOverlay()
        panel.orderOut(nil)
    }

    private func show() {
        guard let appState, let screen = NSScreen.activeMenuBarScreenOrMain else { return }
        let targets = Array(Self.itemsOnBar(appState: appState, screen: screen).prefix(Self.letters.count))
        guard !targets.isEmpty else {
            diagLog.info("No menu bar items to hint on display \(screen.displayID)")
            return
        }
        let hints = zip(Self.letters, targets).map { Hint(letter: $0, item: $1.item, bounds: $1.bounds) }
        present(hints, on: screen)
    }

    /// Puts the badges up over screen's bar and takes the keys. They close on Escape or any other key, on losing the
    /// keys, and on sleep, a session switch or the screen locking, none of which opens an item. ordersFront is false only
    /// in tests, which keep the panel off the screen.
    func present(_ hints: [Hint], on screen: NSScreen, ordersFront: Bool = true) {
        if isShowing { close() }
        let barHeight = screen.getMenuBarHeightEstimate()
        let frame = CGRect(
            x: screen.frame.minX,
            y: screen.frame.maxY - barHeight - Self.hintHeight - 4,
            width: screen.frame.width,
            height: Self.hintHeight + 4
        )
        let panel = HintPanel(contentRect: frame)
        panel.contentView = HintView(hints: hints, screenFrame: screen.frame) { [weak self] hint in
            self?.choose(hint, on: screen.displayID)
        } onCancel: { [weak self] in
            self?.close()
        }
        panel.onResignKey = { [weak self] in self?.close() }
        self.panel = panel
        endObservations = SystemSessionEnd.observe(workspace: workspaceCenter, distributed: distributedCenter) { [weak self] why in
            guard let self, isShowing else { return }
            diagLog.info("Item hints closed, opening nothing: \(why)")
            close()
        }
        if ordersFront { panel.makeKeyAndOrderFront(nil) }
        panel.registerAsMenuBarOverlay()
        diagLog.info("Showing \(hints.count) item hint(s) on display \(screen.displayID)")
    }

    /// The badges' view while they are up, for tests that drive it with keys.
    var hintViewForTesting: HintView? {
        panel?.contentView as? HintView
    }

    private func choose(_ hint: Hint, on displayID: CGDirectDisplayID) {
        close()
        if let openOverride { return openOverride(hint.item, displayID) }
        guard let appState else { return }
        diagLog.info("Hint \(hint.letter) opens \(hint.item.logString)")
        Task {
            await appState.itemManager.clickConcealedItem(item: hint.item, with: .left, on: displayID)
        }
    }

    /// Left-to-right items in shown sections on this screen, excluding Thaw controls.
    private static func itemsOnBar(appState: AppState, screen: NSScreen) -> [(item: MenuBarItem, bounds: CGRect)] {
        let controller = appState.menuBarManager.sectionController
        // The section controller reports Visible as hidden when nothing is revealed, but Visible is always on the bar.
        let shown = MenuBarSection.Name.allCases.filter { $0 == .visible || !controller.isSectionHidden($0) }
        let display = CGDisplayBounds(screen.displayID)
        let displays = NSScreen.allDisplayBoundsCG
        let barHeight = screen.getMenuBarHeightEstimate()
        let laneMinX = MenuBarItemAXProvider.nativeOverflowControlBounds(on: screen.displayID).map(\.minX).min()
            ?? screen.frameOfNotch?.maxX
        return shown
            .flatMap { appState.itemManager.managedItems(for: $0) }
            .compactMap { item -> (item: MenuBarItem, bounds: CGRect)? in
                guard !item.isControlItem, let bounds = ItemHintGeometry.frame(
                    item.bounds, on: display, displays: displays, barHeight: barHeight, laneMinX: laneMinX
                ) else { return nil }
                return (item, bounds)
            }
            .sorted { $0.bounds.minX < $1.bounds.minX }
    }

    struct Hint {
        let letter: Character
        let item: MenuBarItem
        let bounds: CGRect
    }

    /// Takes hint key presses without activating Thaw, preserving the front app's menus.
    private final class HintPanel: NSPanel {
        var onResignKey: (() -> Void)?

        init(contentRect: CGRect) {
            super.init(
                contentRect: contentRect,
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            isFloatingPanel = true
            level = .mainMenu + 1
            backgroundColor = .clear
            isOpaque = false
            hasShadow = false
            hidesOnDeactivate = false
            collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .canJoinAllSpaces, .stationary]
            sharingType = .none
            animationBehavior = .none
        }

        override var canBecomeKey: Bool {
            true
        }

        override func resignKey() {
            super.resignKey()
            onResignKey?()
        }
    }

    /// Escape or any non-hint key closes the badges.
    final class HintView: NSView {
        private let hints: [Hint]
        private let screenFrame: CGRect
        private let onChoose: (Hint) -> Void
        private let onCancel: () -> Void

        /// The hint the arrow keys have reached, nil until one is pressed.
        private(set) var focusedIndex: Int?

        init(hints: [Hint], screenFrame: CGRect, onChoose: @escaping (Hint) -> Void, onCancel: @escaping () -> Void) {
            self.hints = hints
            self.screenFrame = screenFrame
            self.onChoose = onChoose
            self.onCancel = onCancel
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(String(localized: "Menu bar item hints"))
            setAccessibilityHelp(ItemHintNavigation.help)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var acceptsFirstResponder: Bool {
            true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }

        /// Moves the focus, redraws it and tells VoiceOver where it landed.
        func moveFocus(_ move: ItemHintNavigation.Move) {
            guard let index = ItemHintNavigation.focus(after: move, from: focusedIndex, count: hints.count) else {
                return
            }
            focusedIndex = index
            needsDisplay = true
            let hint = hints[index]
            AccessibilityAnnouncements.post(
                ItemHintNavigation.announcement(
                    name: MenuBarItemDisplayName.displayName(for: hint.item),
                    letter: hint.letter,
                    position: index + 1,
                    count: hints.count
                )
            )
        }

        override func keyDown(with event: NSEvent) {
            // Arrows, Home, End, Return and Space, with no modifier but the ones the arrows carry.
            if event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
               let key = ItemHintNavigation.key(forKeyCode: event.keyCode)
            {
                switch key {
                case let .move(move):
                    moveFocus(move)
                case .open:
                    // Return with nothing focused has nothing to open, and still closes the badges.
                    if let focusedIndex { onChoose(hints[focusedIndex]) } else { onCancel() }
                }
                return
            }
            let typed = event.charactersIgnoringModifiers?.lowercased().first
            if let typed, let hint = hints.first(where: { $0.letter == typed }) {
                onChoose(hint)
            } else {
                onCancel()
            }
        }

        override func draw(_: NSRect) {
            let font = NSFont.systemFont(ofSize: 12, weight: .bold)
            for (index, hint) in hints.enumerated() {
                let isFocused = index == focusedIndex
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: font, .foregroundColor: isFocused ? NSColor.white : NSColor.black,
                ]
                let text = String(hint.letter).uppercased() as NSString
                let size = text.size(withAttributes: attributes)
                let badgeWidth = max(size.width + 10, ItemHints.hintHeight - 2)
                // Bounds use top-left global coordinates; view x starts at the screen's left edge.
                let centerX = hint.bounds.midX - screenFrame.minX
                let badge = CGRect(
                    x: centerX - badgeWidth / 2,
                    y: 2,
                    width: badgeWidth,
                    height: ItemHints.hintHeight - 2
                )
                let path = NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5)
                (isFocused ? NSColor.controlAccentColor : NSColor.systemYellow).setFill()
                path.fill()
                // The focused badge is outlined in white as well as filled, so it reads without color.
                (isFocused ? NSColor.white : NSColor.black.withAlphaComponent(0.35)).setStroke()
                path.lineWidth = isFocused ? 2 : 0.5
                path.stroke()
                text.draw(
                    at: CGPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2),
                    withAttributes: attributes
                )
            }
        }
    }
}
