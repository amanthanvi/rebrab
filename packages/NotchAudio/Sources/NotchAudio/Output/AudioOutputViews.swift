//
//  AudioOutputViews.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import AVKit
import CoreAudio
import SwiftUI

/// Audio Output's page in the tray: the current output and its kind (NS-AUD-004), a menu of
/// the outputs to choose from, and the volume where the device allows it (NS-AUD-003). It
/// draws nothing that changes over time.
///
/// CoreAudio devices are switched through Rebrab's own menu, which works from the Island's
/// nonactivating panel without activating Rebrab.
struct AudioOutputTrayView: View {
    /// Whether the AirPlay route picker shows. Off until the Island holds the tray open while a
    /// module's popover is up, and keeps Escape and clicks in the popover from closing the tray
    /// (the shell change in #37). Until then a pointer move into the popover, a click on a
    /// receiver or Escape would close the tray under it.
    static let showsRoutePicker = false

    let controller: AudioOutputController
    /// The slider's value while a drag holds it, so the device's echoes don't move it.
    @State private var dragging: Float?
    /// The output a drag began on: once the output is another, the drag sets nothing until it
    /// ends.
    @State private var dragDevice: AudioObjectID?

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: controller.current?.kind.systemImage ?? "speaker.slash")
                .font(.system(size: 34, weight: .regular))
                .frame(width: 64, height: 64)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.current?.name ?? String(localized: "No audio output"))
                        .font(.headline)
                        .lineLimit(1)
                    Text(controller.current?.kind.label ?? String(localized: "No audio output is connected."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 12) {
                    outputMenu
                    if Self.showsRoutePicker {
                        AudioRoutePicker()
                            .frame(width: 28, height: 24)
                            .help("AirPlay")
                    }
                }
                volume
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
    }

    /// The outputs to choose from, as a menu, which works from the nonactivating panel without
    /// activating Rebrab.
    private var outputMenu: some View {
        Menu {
            ForEach(controller.outputs) { device in
                Button {
                    controller.select(device)
                } label: {
                    if device.id == controller.current?.id {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            Text("Output")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(controller.outputs.isEmpty)
        .accessibilityLabel("Output")
    }

    @ViewBuilder private var volume: some View {
        let state = controller.volume
        if state.canSet, let level = state.level {
            // A drag begun on another output doesn't show its level on this one.
            let held = dragDevice == controller.current?.id ? dragging : nil
            let shown = held ?? level
            HStack(spacing: 8) {
                Image(systemName: AudioOutputVolume.systemImage(for: shown, muted: state.isMuted && held == nil))
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { Double(shown) },
                        set: { value in
                            let level = AudioOutputVolume.clamp(Float(value))
                            if controller.setVolume(level, on: dragDevice), dragging != nil {
                                dragging = level
                            }
                        }
                    ),
                    in: 0 ... 1,
                    onEditingChanged: { editing in
                        dragging = editing ? shown : nil
                        dragDevice = editing ? controller.current?.id : nil
                    }
                )
                .controlSize(.mini)
                // A slider torn down mid-drag may never report the drag's end.
                .onDisappear {
                    dragging = nil
                    dragDevice = nil
                }
                .accessibilityLabel("Volume")
                .accessibilityValue(state.isMuted ? Text("Muted") : Text("\(Int((shown * 100).rounded())) percent"))
            }
        } else if controller.current != nil {
            Text("This output sets its own volume.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// The system's AirPlay route picker, drawn white on a dark appearance to match the tray.
/// Its coordinator knows while the routes show, so the tray can be held open then.
struct AudioRoutePicker: NSViewRepresentable {
    var onPresentingChange: @MainActor (Bool) -> Void = { _ in }

    func makeCoordinator() -> RoutePickerCoordinator {
        RoutePickerCoordinator(onPresentingChange: onPresentingChange)
    }

    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.appearance = NSAppearance(named: .darkAqua)
        picker.setRoutePickerButtonColor(.white, for: .normal)
        picker.setRoutePickerButtonColor(.white, for: .active)
        picker.delegate = context.coordinator
        picker.setAccessibilityLabel(String(localized: "AirPlay"))
        return picker
    }

    func updateNSView(_: AVRoutePickerView, context: Context) {
        context.coordinator.onPresentingChange = onPresentingChange
    }
}

/// Follows the route picker's popover: shown from `willBeginPresentingRoutes` until
/// `didEndPresentingRoutes`.
@MainActor
final class RoutePickerCoordinator: NSObject, AVRoutePickerViewDelegate {
    var onPresentingChange: @MainActor (Bool) -> Void
    private(set) var isPresenting = false

    init(onPresentingChange: @escaping @MainActor (Bool) -> Void) {
        self.onPresentingChange = onPresentingChange
    }

    nonisolated func routePickerViewWillBeginPresentingRoutes(_: AVRoutePickerView) {
        MainActor.assumeIsolated { presenting(true) }
    }

    nonisolated func routePickerViewDidEndPresentingRoutes(_: AVRoutePickerView) {
        MainActor.assumeIsolated { presenting(false) }
    }

    func presenting(_ shown: Bool) {
        guard isPresenting != shown else { return }
        isPresenting = shown
        onPresentingChange(shown)
    }
}

/// The ear's content when the output changes: the new output's kind.
struct AudioOutputCompactView: View {
    let controller: AudioOutputController

    var body: some View {
        Image(systemName: controller.current?.kind.systemImage ?? "hifispeaker")
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel(controller.current.map { Text("Output: \($0.name)") } ?? Text("Audio output"))
    }
}
