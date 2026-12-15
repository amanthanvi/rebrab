//
//  RebrabHUD.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3
//
//  Ported from ThawHUD in ThawUI 1.5.2 (https://github.com/thaw-app/ThawUI),
//  Copyright (Thaw) © 2026 Toni Förster, GPL-3.0, and modified: only show()
//  sizes the panel (see show).

import AppKit
import SwiftUI
import ThawUI

/// A capsule under the menu bar confirming actions that otherwise succeed invisibly. Its single reused panel
/// never takes key from the app in front, appears at once, fades out briefly and never stacks under a held hotkey.
@MainActor
enum RebrabHUD {
    /// How tall the menu bar is on a screen. The app delegate sets the app's own estimate at launch.
    static var menuBarHeight: (NSScreen) -> CGFloat = { screen in
        ThawHUDPlacement.menuBarHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame, fallback: NSStatusBar.system.thickness)
    }

    /// Long enough to read two words after the eye moves to it, gone before it needs dismissing.
    static let duration: Duration = .milliseconds(1200)

    /// Where the panel is retained: an NSPanel nobody owns is released out from under its own dismissal.
    @MainActor final class Slot {
        var panel: NSPanel?
    }

    /// The one slot every HUD shows in.
    private static let sharedSlot = Slot()

    #if DEBUG
        /// Set by a test to show its HUDs in a slot of its own for one task, so a HUD another test shows in
        /// parallel can't resize its panel. Only Debug builds, which tests run, have it.
        @TaskLocal static var slotForTesting: Slot?

        private static var slot: Slot {
            slotForTesting ?? sharedSlot
        }

        /// Set by a test to put its HUDs up somewhere nothing can be seen, as `present` would put them on screen.
        @TaskLocal static var presentForTesting: (@MainActor @Sendable (NSPanel) -> Void)?
    #else
        private static var slot: Slot {
            sharedSlot
        }
    #endif

    /// Cancelled and replaced when a second HUD arrives before this one expires.
    private static var dismissal: Task<Void, Never>?

    /// Reads a capsule's text to VoiceOver, which can't reach the click-through panel. Tests replace it.
    static var announce: (String) -> Void = { text in
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    /// The fade-out, kept under Reduce Motion since only opacity changes.
    static let fadeDuration: TimeInterval = 0.15

    /// Counts shows, so a fade that ends after a newer show leaves that one up.
    private static var showCount = 0

    /// Shows a confirmation capsule and dismisses it after displayDuration.
    ///
    /// The text says what just happened, best in one to four words; give a sentence a longer duration. The capsule truncates
    /// it at the screen's width. With no screen it follows the pointer; event-driven callers pass one, as the pointer may be
    /// elsewhere, and the user's placement choice, as a banner in the center covers the work.
    static func show(
        symbol: String? = nil,
        text: LocalizedStringResource,
        tint: Color? = nil,
        on screen: NSScreen? = nil,
        placement: ThawHUDPlacement = .center,
        displayDuration: Duration = RebrabHUD.duration
    ) {
        dismissal?.cancel()

        guard let screen = screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            return
        }

        let slot = slot
        let panel = slot.panel ?? makePanel()
        slot.panel = panel
        showCount += 1
        // A fade still running from the previous capsule ends now, at full opacity.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }

        let host = NSHostingView(rootView: RebrabHUDCard(symbol: symbol, text: text, tint: tint))
        // Only this function sizes the panel. As the panel's content view the hosting view also resized
        // the panel after each layout pass, and for some texts the two never agreed: AppKit gave up the
        // constraint pass and the app crashed (M1 gate). So it is measured, then hosted inside a plain
        // view that fills the panel, where it sizes nothing.
        let fitted = host.fittingSize
        panel.contentView = PanelContent(hosting: host)
        panel.setFrame(frame(fitting: fitted, placement: placement, on: screen), display: true)
        // A confirmation often arrives while another app is in front.
        present(panel)
        announce(String(localized: text))

        dismissal = Task {
            try? await Task.sleep(for: displayDuration)
            guard !Task.isCancelled else { return }
            fadeOut(slot)
        }
    }

    private static func present(_ panel: NSPanel) {
        #if DEBUG
            if let presentForTesting { return presentForTesting(panel) }
        #endif
        panel.orderFrontRegardless()
    }

    /// The capsule's frame on screen, in whole points, so the panel and its content agree on one size.
    static func frame(fitting fitted: CGSize, placement: ThawHUDPlacement, on screen: NSScreen) -> CGRect {
        let size = CGSize(width: fitted.width.rounded(.up), height: fitted.height.rounded(.up))
        return placement.frame(fitting: size, screenFrame: screen.frame, menuBarHeight: menuBarHeight(screen)).integral
    }

    private static func fadeOut(_ slot: Slot) {
        guard let panel = slot.panel else { return }
        let shown = showCount
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                guard shown == showCount else { return }
                dismiss(slot)
            }
        }
    }

    /// Idempotent: a cancelled dismissal that raced a second show finds nothing to close.
    static func dismiss() {
        dismiss(slot)
    }

    /// Closes the panel: the fade's end (fadeOut) or a dismissal now. A panel only ordered out stayed alive in the app's
    /// process, one per HUD (#326), and nothing reuses one once it leaves the slot: show() makes a new one.
    private static func dismiss(_ slot: Slot) {
        guard let panel = slot.panel else { return }
        slot.panel = nil
        panel.orderOut(nil)
        panel.close()
    }

    /// The panel on screen now, for tests.
    static var currentPanel: NSPanel? {
        slot.panel
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // dismiss(_:) closes it while the slot or a test may still hold it.
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above ordinary windows and full-screen apps, below menu bar overlays: a confirmation annotates the desktop.
        panel.level = .statusBar
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .canJoinAllSpaces, .stationary]
        panel.hidesOnDeactivate = false
        panel.canHide = false
        // A label, never a target: clicks fall through to whatever is behind.
        panel.ignoresMouseEvents = true
        return panel
    }
}

/// An optional symbol beside text, on panel glass so it doesn't read as an OS alert.
private struct RebrabHUDCard: View {
    let symbol: String?
    let text: LocalizedStringResource
    let tint: Color?

    var body: some View {
        HStack(spacing: ThawSpacing.base) {
            if let symbol {
                Image(systemName: symbol)
                    .font(ThawType.symbol.weight(.semibold))
                    .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            }
            Text(text)
                .font(ThawType.heading)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, ThawSpacing.gutter)
        .padding(.vertical, 9)
        // The width stays free so text wider than the screen truncates inside the capsule.
        .fixedSize(horizontal: false, vertical: true)
        .thawGlass(.panel, in: Capsule(style: .continuous))
        // The panel is non-activating and ignores the mouse; show() announces the text instead.
        .accessibilityHidden(true)
    }
}
