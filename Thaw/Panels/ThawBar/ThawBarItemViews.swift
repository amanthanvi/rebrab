//
//  ThawBarItemViews.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarModel
import SwiftUI
import ThawUI

// MARK: - ThawBarItemView

struct ThawBarItemView: View {
    private static let diagLog = DiagLog(category: "ThawBar.ItemView")

    let itemManager: MenuBarItemManager
    let menuBarManager: MenuBarManager

    let item: MenuBarItem
    let section: MenuBarSection.Name
    let displayID: CGDirectDisplayID
    /// The menu bar height glyphs fit to, and the Thaw Bar's item size.
    let sizing: ThawBarItemSize
    let tooltipDelay: TimeInterval
    let displayImage: MenuBarItemDisplayImage?
    /// Whether this tile was drawn as a macOS-folded item (captured at draw time, never recomputed at click).
    var isFoldedOrigin = false
    /// Whether the keyboard has highlighted this item.
    var isKeyboardFocused = false
    /// Told when the pointer enters this item, so the keyboard highlight can
    /// give way to it.
    var onPointerEntered: () -> Void = { /* Items outside a keyboard-driven list have no highlight to clear. */ }

    @State private var isHovered = false
    @State private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Hover and keyboard highlight look the same: both say "this one".
    private var isHighlighted: Bool {
        isHovered || isKeyboardFocused
    }

    private var leftClickAction: () -> Void {
        clickAction(with: .left)
    }

    private var rightClickAction: () -> Void {
        clickAction(with: .right)
    }

    /// Thaw's own menu for the item, on Option-right-click. The same menu the
    /// Layout editor and search offer, plus a way into Layout. A folded item matched
    /// only by its process gets the way into Layout alone (tileMenu).
    private var thawMenuProvider: () -> NSMenu? {
        let item = self.item
        return { [weak itemManager] in
            guard let appState = itemManager?.appState else { return nil }
            return Self.tileMenu(for: item, match: appState.nativeOverflowPresence.match(of: item), appState: appState) {
                appState.menuBarManager.thawBarPanelIfCreated?.close()
                MenuBarSearchItemActions.openSettings(appState: appState)
            }
        }
    }

    /// A tile's menu. An item the overflow listing matched only by its process (FoldedMatch.processOnly) offers no
    /// action that changes anything: only Open Layout Settings… (M2 S3).
    static func tileMenu(for item: MenuBarItem, match: FoldedMatch?, appState: AppState?, openSettings: @escaping @MainActor () -> Void) -> NSMenu? {
        if match == .processOnly { return MenuBarSearchItemActions.settingsOnlyMenu(openSettings: openSettings) }
        guard let appState else { return nil }
        return MenuBarSearchItemActions.menu(for: item, appState: appState, openSettings: openSettings)
    }

    static func logClickCompleted(button: CGMouseButton, item: MenuBarItem, duration: Duration) {
        diagLog.debug(
            "click(\(button == .left ? "left" : "right")): completed the item in \(Int(duration.milliseconds))ms (macOS 27 concealed-item path)"
        )
    }

    private func clickAction(with button: CGMouseButton) -> () -> Void {
        let item = self.item
        let section = self.section
        let displayID = self.displayID
        let foldedOrigin = self.isFoldedOrigin
        return { [weak itemManager, weak menuBarManager] in
            guard let itemManager, let menuBarManager else { return }
            Self.triggerClick(
                item: item,
                section: section,
                displayID: displayID,
                foldedOrigin: foldedOrigin,
                button: button,
                itemManager: itemManager,
                menuBarManager: menuBarManager
            )
        }
    }

    /// Pressed in, lifted while highlighted, or at rest. Reduce Motion drops the lift.
    private var glyphScale: CGFloat {
        if isPressed {
            return 0.96
        }
        return isHighlighted && !reduceMotion ? 1.12 : 1.0
    }

    var body: some View {
        if let image = displayImage {
            // Colour icons keep their own colours so they stay recognizable;
            // single-ink captures take the bar's ink, since the bar they were
            // cropped from can be the opposite brightness of this one.
            // With "Show app icons beside items" on, the owning app's icon sits before the picture (MB-SB-017).
            HStack(spacing: ThawBarAppIconBadge.spacing) {
                if itemManager.appState?.settings.thawBar.showAppIconsInThawBar == true,
                   let badge = ThawBarAppIconBadge.icon(for: item)
                {
                    ThawBarAppIconBadgeView(icon: badge)
                }
                MenuBarItemGlyph(
                    image: image,
                    fittingHeight: sizing.fittingHeight,
                    reinksCaptures: true,
                    drawnSize: sizing.glyphSize(for: image)
                )
            }
            .contentShape(Rectangle())
            .background {
                if isHighlighted || isPressed {
                    Color.clear.thawGlass(
                        .selection(.accentColor, strength: isPressed ? .selected : .hover),
                        in: RoundedRectangle(cornerRadius: ThawRadius.control, style: .continuous)
                    )
                }
            }
            // Stronger lift than the 1.02 row token for the small glyph. Reduce
            // Motion drops the lift and leaves the hover wash. Only the pointer
            // springs it; arrow keys move the highlight at once, and a press shows at once.
            .scaleEffect(glyphScale)
            .thawAnimation(ThawMotion.interactive, value: isHovered)
            .overlay {
                ThawBarItemClickView(
                    item: item,
                    tooltipDelay: tooltipDelay,
                    leftClickAction: leftClickAction,
                    rightClickAction: rightClickAction,
                    onHover: { hovering in
                        isHovered = hovering
                        if hovering {
                            onPointerEntered()
                        }
                    },
                    thawMenuProvider: thawMenuProvider,
                    onPress: { isPressed = $0 },
                    tooltipNote: isFoldedOrigin && GroupFolders.folderID(of: item.tag) == nil && !itemManager.canOpenFoldedItem(item, on: displayID)
                        ? HostedPressRule.overflowMenuNoteText : nil,
                    appState: itemManager.appState
                )
            }
            // displayName mints an NSRunningApplication per call, faster than
            // the autorelease pool drains here; MenuBarItemDisplayName caches.
            // One element, named for the item; the badge is decoration.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(GroupFolders.shownName(of: item, appState: itemManager.appState) ?? MenuBarItemDisplayName.displayName(for: item))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, leftClickAction)
            .accessibilityAction(named: "Click", leftClickAction)
            .accessibilityAction(named: "Right-click", rightClickAction)
        }
    }
}

// MARK: - ThawBarItemClickView

struct ThawBarItemClickView: NSViewRepresentable {
    final class Represented: NSView {
        private static let diagLog = DiagLog(category: "ThawBar.ItemView")

        var item: MenuBarItem
        var tooltipDelay: TimeInterval

        var leftClickAction: () -> Void
        var rightClickAction: () -> Void
        var onHover: (Bool) -> Void

        private var leftPress = ThawBarItemPress()
        private var rightPress = ThawBarItemPress()
        /// Told when a press starts, and when it ends or turns into a drag of the panel.
        var onPress: (Bool) -> Void = { _ in /* Set by the SwiftUI side. */ }
        /// A second line for the tooltip (HostedPressRule.overflowMenuNote).
        var tooltipNote: String?
        /// The tooltip names no item behind the reveal lock, and nothing with no app state to ask (MB-SEC-056, 06#5).
        weak var appState: AppState?

        /// Resolved through MenuBarItemDisplayName so the continuous
        /// updateNSView calls do not leak an NSRunningApplication per tick.
        lazy var tooltipController: CustomTooltipController = {
            let controller = CustomTooltipController(text: MenuBarItemDisplayName.displayName(for: item), view: self)
            controller.canShow = { [weak self] in
                self.flatMap { view in view.appState.map { !$0.menuBarManager.revealGate.isScreened(view.item.uniqueIdentifier) } } ?? false
            }
            // A folder icon's saved label follows a relock a turn late; its group, screened now, doesn't.
            controller.textNow = { [weak self] in
                guard let self, let name = GroupFolders.shownName(of: item, appState: appState) else { return nil }
                return tooltipNote.map { "\(name)\n\($0)" } ?? name
            }
            return controller
        }()

        private var tooltipTrackingArea: NSTrackingArea?

        init(
            item: MenuBarItem,
            tooltipDelay: TimeInterval,
            leftClickAction: @escaping () -> Void,
            rightClickAction: @escaping () -> Void,
            onHover: @escaping (Bool) -> Void
        ) {
            self.item = item
            self.tooltipDelay = tooltipDelay
            self.leftClickAction = leftClickAction
            self.rightClickAction = rightClickAction
            self.onHover = onHover
            super.init(frame: .zero)
        }

        func update(
            item: MenuBarItem,
            tooltipDelay: TimeInterval,
            leftClickAction: @escaping () -> Void,
            rightClickAction: @escaping () -> Void,
            onHover: @escaping (Bool) -> Void
        ) {
            self.item = item
            self.tooltipDelay = tooltipDelay
            self.leftClickAction = leftClickAction
            self.rightClickAction = rightClickAction
            self.onHover = onHover
            let name = MenuBarItemDisplayName.displayName(for: item)
            tooltipController.text = tooltipNote.map { "\(name)\n\($0)" } ?? name
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tooltipTrackingArea {
                removeTrackingArea(tooltipTrackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tooltipTrackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            tooltipController.scheduleShow(delay: tooltipDelay)
            onHover(true)
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            tooltipController.cancel()
            onHover(false)
            onPress(false)
        }

        /// Leaving its window (the Bar closing, or its row rebuilt) sends no mouseExited, so it ends the tooltip (06#5).
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                leftPress.ended()
                rightPress.ended()
                tooltipController.cancel()
            }
        }

        override func mouseDown(with event: NSEvent) {
            super.mouseDown(with: event)
            tooltipController.cancel()
            leftPress.began(at: screenPoint(for: event), target: guardedTarget(for: event))
            Self.diagLog.debug("press(left): began on \(item.logString)")
            onPress(true)
        }

        override func mouseDragged(with event: NSEvent) {
            super.mouseDragged(with: event)
            if leftPress.isActive, !leftPress.isClick(at: screenPoint(for: event)) {
                leftPress.ended()
                onPress(false)
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            rightPress.ended()
            // Option-right-click is Thaw's own menu for the item; a plain
            // right-click still goes to the app's secondary menu.
            if event.modifierFlags.contains(.option), let menu = thawMenu() {
                tooltipController.cancel()
                NSMenu.popUpContextMenu(menu, with: event, for: self)
                return
            }
            super.rightMouseDown(with: event)
            tooltipController.cancel()
            rightPress.began(at: screenPoint(for: event), target: guardedTarget(for: event))
        }

        override func rightMouseDragged(with event: NSEvent) {
            super.rightMouseDragged(with: event)
            if !rightPress.isClick(at: screenPoint(for: event)) { rightPress.ended() }
        }

        /// The item menu every Thaw surface offers. See LayoutBarItemMenu.
        var thawMenuProvider: (() -> NSMenu?)?

        private func thawMenu() -> NSMenu? {
            thawMenuProvider?()
        }

        override func mouseUp(with event: NSEvent) {
            super.mouseUp(with: event)
            let pressBegan = leftPress.isActive
            let isClick = leftPress.released(at: screenPoint(for: event), target: guardedTarget(for: event))
            onPress(false)
            if isClick {
                leftClickAction()
            } else {
                // Says why a press that reached the item opened nothing.
                Self.diagLog.debug("press(left): released on \(item.logString) without a click (press began here: \(pressBegan))")
            }
        }

        override func rightMouseUp(with event: NSEvent) {
            super.rightMouseUp(with: event)
            let isClick = rightPress.released(at: screenPoint(for: event), target: guardedTarget(for: event))
            if isClick {
                rightClickAction()
            }
        }
    }

    let item: MenuBarItem
    let tooltipDelay: TimeInterval

    let leftClickAction: () -> Void
    let rightClickAction: () -> Void
    let onHover: (Bool) -> Void

    /// Builds Thaw's item menu on demand. Nil where no app state is at hand.
    var thawMenuProvider: (() -> NSMenu?)?
    var onPress: (Bool) -> Void = { _ in /* Callers without a pressed look ignore presses. */ }
    var tooltipNote: String?
    let appState: AppState?

    func makeNSView(context _: Context) -> Represented {
        let view = Represented(
            item: item,
            tooltipDelay: tooltipDelay,
            leftClickAction: leftClickAction,
            rightClickAction: rightClickAction,
            onHover: onHover
        )
        view.thawMenuProvider = thawMenuProvider
        view.onPress = onPress
        view.tooltipNote = tooltipNote
        view.appState = appState
        return view
    }

    func updateNSView(_ nsView: Represented, context _: Context) {
        // Keep the backing NSView in sync with SwiftUI updates; tooltip text,
        // tooltip timing, and click handlers can all change after creation.
        nsView.tooltipNote = tooltipNote
        nsView.update(
            item: item,
            tooltipDelay: tooltipDelay,
            leftClickAction: leftClickAction,
            rightClickAction: rightClickAction,
            onHover: onHover
        )
        nsView.thawMenuProvider = thawMenuProvider
        nsView.onPress = onPress
        nsView.appState = appState
    }
}
