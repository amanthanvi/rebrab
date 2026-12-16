//
//  NotchTrayWidgetButton.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// A tray shown on hover belongs to an inactive app. This native button takes the
/// first click without activating Rebrab. The widget supplies the visible label.
public struct NotchTrayWidgetButton: NSViewRepresentable {
    private let label: String
    private let action: @MainActor () -> Void

    public init(_ label: String, action: @escaping @MainActor () -> Void) {
        self.label = label
        self.action = action
    }

    public func makeNSView(context _: Context) -> NSButton {
        let button = FirstClickButton(frame: .zero)
        button.title = ""
        button.isBordered = false
        button.isTransparent = true
        button.target = button
        button.action = #selector(FirstClickButton.press)
        return button
    }

    public func updateNSView(_ button: NSButton, context _: Context) {
        button.setAccessibilityLabel(label)
        button.toolTip = label
        (button as? FirstClickButton)?.perform = action
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView _: NSButton, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }
}

private final class FirstClickButton: NSButton {
    var perform: (@MainActor () -> Void)?

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    @objc func press() { perform?() }
}
