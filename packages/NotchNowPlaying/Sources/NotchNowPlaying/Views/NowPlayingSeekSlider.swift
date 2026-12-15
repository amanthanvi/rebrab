//
//  NowPlayingSeekSlider.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// Uses AppKit's tracking call to identify pointer edits independently of control actions.
struct NowPlayingSeekSlider: NSViewRepresentable {
    let rendered: ScrubberSeeker.Render
    let seeker: ScrubberSeeker
    let enabled: Bool
    let label: String
    let description: String

    func makeNSView(context _: Context) -> PointerSlider {
        let slider = PointerSlider(frame: .zero)
        slider.controlSize = .mini
        slider.isContinuous = true
        slider.target = slider
        slider.action = #selector(PointerSlider.changed)
        return slider
    }

    func updateNSView(_ slider: PointerSlider, context _: Context) {
        slider.setAccessibilityLabel(label)
        slider.setAccessibilityValueDescription(description)
        slider.isEnabled = enabled
        guard !slider.isTrackingPointer else { return }
        slider.minValue = 0
        slider.maxValue = max(rendered.duration, 1)
        slider.doubleValue = rendered.position
        slider.edits = .init(
            value: { seeker.valueSet($0, rendered: rendered, pointer: $1) },
            tracking: { seeker.editingChanged($0, rendered: rendered, pointer: $1) }
        )
    }

    struct Edits {
        let value: (Double, UUID?) -> Void
        let tracking: (Bool, UUID) -> Void
    }

    final class PointerSlider: NSSlider {
        var edits: Edits?
        private var pointer: UUID?
        var isTrackingPointer: Bool { pointer != nil }

        @objc func changed() {
            edits?.value(doubleValue, pointer)
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled, let edits else { return }
            let id = UUID()
            pointer = id
            edits.tracking(true, id)
            super.mouseDown(with: event)
            edits.tracking(false, id)
            pointer = nil
        }
    }
}
