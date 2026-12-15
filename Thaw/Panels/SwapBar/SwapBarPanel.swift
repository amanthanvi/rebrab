//
//  SwapBarPanel.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// Floating, non-activating but key-capable panel. Only ever ordered front
/// regardless, so it takes key on a deliberate click alone.
final class SwapBarPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle,
        ]
        isMovableByWindowBackground = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    /// Escape resigns key by ordering out and back; closing would change a
    /// setting. No animation, so nothing flashes.
    override func cancelOperation(_: Any?) {
        guard isKeyWindow else { return }
        orderOut(nil)
        orderFrontRegardless()
    }

    /// The bar's hosting view, held inside a plain content view so it never resizes the panel (see PanelContent).
    private(set) var hostingView: SwapBarHostingView?

    /// The bar's own size in whole points: measured as it is first hosted, then as the bar reports it. Inside
    /// PanelContent the hosting view no longer measures anything itself.
    private(set) var fittingContentSize = CGSize.zero

    func present(_ rootView: SwapBarView) {
        if let hostingView {
            hostingView.rootView = rootView
            return
        }
        let host = SwapBarHostingView(rootView: rootView)
        fittingContentSize = Self.wholePoints(host.fittingSize)
        contentView = PanelContent(hosting: host)
        hostingView = host
        // Laid out once in the panel before it is placed or shown, so the bar reports the size it really draws at:
        // its menu measures a few points wider offscreen than in a window.
        setContentSize(fittingContentSize)
        contentView?.layoutSubtreeIfNeeded()
    }

    /// Takes the size the bar reported, and says whether it differs from the one the panel was fitted to.
    func adoptContentSize(_ size: CGSize) -> Bool {
        let size = Self.wholePoints(size)
        guard size.width > 0, size.height > 0, size != fittingContentSize else { return false }
        fittingContentSize = size
        return true
    }

    static func wholePoints(_ size: CGSize) -> CGSize {
        CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }
}

/// Accepts the first click, so a press acts before the panel is key.
final class SwapBarHostingView: NSHostingView<SwapBarView> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }
}
