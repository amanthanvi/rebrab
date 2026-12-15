//
//  PanelContent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// A plain view that fills a panel and holds a hosting view filling it in turn. A hosting view that is its
/// window's content view can resize the window after layout whatever its sizing options say, and when the
/// owner also sets the frame the two can disagree until AppKit gives up the constraint pass and crashes the
/// app (the M1 gate's HUD). One level down, the hosting view never resizes the window, so the panel keeps the
/// frame its owner gives it. It takes no clicks of its own: a point the hosting view turns down finds no view.
final class PanelContent: NSView {
    /// host is measured, if it needs to be, before it comes here; from now on it sizes nothing.
    init(hosting host: NSHostingView<some View>) {
        super.init(frame: .zero)
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
