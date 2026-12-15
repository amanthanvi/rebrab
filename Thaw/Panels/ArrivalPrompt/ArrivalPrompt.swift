//
//  ArrivalPrompt.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI

/// MB-SEC-042's prompt: a popover from Rebrab's icon, one row per app waiting for an answer (ArrivalTriage). It opens on the
/// first click on the icon after a new question arrives (clickAction), or from "New icons waiting…" in the icon's menu, and
/// never on its own over the user's work.
@MainActor
final class ArrivalPrompt: NSObject, NSPopoverDelegate {
    private static let diagLog = DiagLog(category: "ArrivalPrompt")

    /// What a click on Rebrab's icon does about the prompt.
    enum ClickAction: Equatable {
        /// The prompt is open: the click closes it.
        case close
        /// The press that opened this click just closed the prompt (an outside press, on the icon): nothing more.
        case swallow
        /// The first click since a new question: the prompt opens.
        case open
        /// The icon's own action: nothing waits, the prompt was dismissed since the last new question, a section is
        /// revealed, or the Rebrab Bar is shown.
        case iconsOwn
    }

    /// The prompt's part in a click on Rebrab's icon. A dismissed prompt hands the clicks back until another question
    /// arrives; the questions still wait behind the dot and the menu's entry.
    nonisolated static func clickAction(
        isShown: Bool,
        isWaiting: Bool,
        handedBack: Bool,
        revealed: Bool,
        barShown: Bool,
        recentlyDismissed: Bool
    ) -> ClickAction {
        if isShown { return .close }
        if recentlyDismissed { return .swallow }
        guard isWaiting, !handedBack, !revealed, !barShown else { return .iconsOwn }
        return .open
    }

    /// The release of a press that just closed the prompt from outside comes within this, and doesn't reopen it
    /// (ControlItemPanel's guard).
    private static let reopenGuard: Duration = .milliseconds(350)

    private weak var appState: AppState?
    private weak var triage: ArrivalTriage?
    private var popover: NSPopover?
    /// The invisible window that anchors the popover when the icon's button can't (macOS 27's zero-height hosted button).
    private let anchor = PopoverAnchor()
    private var dismissMonitor: EventMonitor?
    /// When an outside press last took the prompt down.
    private var lastOutsideDismissal: ContinuousClock.Instant?

    func performSetup(appState: AppState, triage: ArrivalTriage) {
        self.appState = appState
        self.triage = triage
    }

    var isShown: Bool {
        popover?.isShown ?? false
    }

    /// The icon's click: returns true when the prompt took it (closed, swallowed or opened), false for the icon's own action.
    func toggleIfWaiting(anchor button: NSStatusBarButton?) -> Bool {
        triage?.tidy()
        let menuBarManager = appState?.menuBarManager
        let action = Self.clickAction(
            isShown: isShown,
            isWaiting: triage?.isWaiting ?? false,
            handedBack: triage?.handedBack ?? true,
            revealed: menuBarManager?.sectionController.revealedSection != nil,
            barShown: menuBarManager?.thawBarPanelIfCreated?.isVisible == true,
            recentlyDismissed: lastOutsideDismissal.map { $0.duration(to: .now) < Self.reopenGuard } ?? false
        )
        switch action {
        case .close:
            hide()
            return true
        case .swallow:
            lastOutsideDismissal = nil
            return true
        case .iconsOwn:
            return false
        case .open:
            return show(anchor: button)
        }
    }

    /// "New icons waiting…" in the icon's menu: the prompt, whatever the clicks do now.
    func openFromMenu() {
        triage?.tidy()
        guard triage?.isWaiting == true else { return }
        show(anchor: nil)
    }

    func hide() {
        dismissMonitor?.stop()
        dismissMonitor = nil
        let closing = popover
        popover = nil
        closing?.performClose(nil)
        anchor.hide()
        if closing != nil { triage?.promptClosed() }
    }

    /// A transient popover starts closing on the press itself, before the icon's button sends its action (on mouse down),
    /// so the press that closed it from the icon finds it dismissed and is swallowed.
    func popoverWillClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        lastOutsideDismissal = .now
    }

    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        // Closed by AppKit, not by hide(): an outside press, as the monitor counts one.
        lastOutsideDismissal = .now
        dismissMonitor?.stop()
        dismissMonitor = nil
        popover = nil
        anchor.hide()
        triage?.promptClosed()
    }

    /// Shows the prompt; false when it has no anchor, so the click goes on to the icon's own action.
    @discardableResult
    private func show(anchor button: NSStatusBarButton?) -> Bool {
        guard let appState, let triage else { return false }
        hide()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.appearance = NSApp.effectiveAppearance
        let view = ArrivalPromptView(
            triage: triage,
            questions: triage.inbox.questions,
            answers: ArrivalTriage.answers(alwaysHiddenEnabled: appState.settings.layout.isAlwaysHiddenSectionEnabled),
            names: { [weak appState] question in appState.map { Self.names(of: question, in: $0) } ?? (question.app, nil) },
            close: { [weak self] in self?.hide() }
        )
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        if let button, let window = button.window, window.isVisible, window.frame.height > 0, !button.bounds.isEmpty {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } else if let frame = appState.controlItemPanel.anchorFrame(fallbackPoint: button == nil ? nil : MouseHelpers.locationAppKit),
                  let anchorView = anchor.view(at: frame.origin)
        {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        } else {
            Self.diagLog.warning("no anchor for the new items prompt; not showing it")
            return false
        }
        self.popover = popover
        // The rows answer the keyboard, and a popover only becomes key once it is on screen.
        popover.contentViewController?.view.window?.makeKey()
        dismissMonitor = EventMonitor.startPassive(for: [.leftMouseDown, .rightMouseDown], scope: .global) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isShown else { return }
                self.lastOutsideDismissal = .now
                self.hide()
            }
        }
        return true
    }

    /// The app's name, and the name Layout shows for the question's icon when the cache lists it.
    private static func names(of question: ArrivalInbox.Question, in appState: AppState) -> (app: String, icon: String?) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: question.app).first?.localizedName
        guard let item = appState.itemManager.managedItems.first(where: { $0.canonicalIdentifier == question.identifier }) else {
            return (running ?? question.app, nil)
        }
        let app = MenuBarItemDisplayName.ownerName(for: item) ?? running ?? question.app
        let icon = MenuBarItemDisplayName.displayName(for: item)
        return (app, icon == app ? nil : icon)
    }

    // MARK: The dot

    /// image with a dot at its top right while a question waits: what tells the user to click the icon.
    nonisolated static func dotted(_ image: NSImage?, when waiting: Bool) -> NSImage? {
        guard waiting, let image else { return image }
        let diameter: CGFloat = 5
        let dotted = NSImage(size: image.size, flipped: false) { bounds in
            image.draw(in: bounds)
            let dot = CGRect(x: bounds.maxX - diameter, y: bounds.maxY - diameter, width: diameter, height: diameter)
            // A clear ring keeps the dot apart from the icon it sits on.
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            (image.isTemplate ? NSColor.black : NSColor.controlAccentColor).setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        dotted.isTemplate = image.isTemplate
        dotted.accessibilityDescription = String(localized: "Rebrab: a new app waits for you to say where its icons go")
        return dotted
    }
}
