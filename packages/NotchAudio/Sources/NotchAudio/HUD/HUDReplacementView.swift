//
//  HUDReplacementView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

/// Activation is per session, independent for volume and the built-in display.
struct HUDReplacementView: View {
    let controller: HUDController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Replace the macOS indicator").font(.headline)
            Text("To check a control, tap its up, down and up keys once each near the middle of its range. Wait for the level after each tap.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if controller.settings.showsVolume, !controller.baseVerification.volume {
                choice(.volume, title: "Replace volume for this session")
                if controller.calibration.feedbackBlocked {
                    Text("Volume replacement requires sound feedback to be off in System Settings › Sound.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if controller.calibration.active[.volume] == nil {
                    Text("Enable only if you heard no feedback sound during the check.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if controller.settings.showsBrightness, !controller.baseVerification.brightness {
                choice(.brightness, title: "Replace display brightness for this session")
                Text("The next brightness press stays with macOS while Rebrab checks the display by setting its current level again. Dimmer steps below the tested range stay with macOS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func choice(_ part: HUDPart, title: LocalizedStringKey) -> some View {
        let active = controller.calibration.active[part] != nil
        let available = controller.calibration.candidate(part, at: controller.now()) != nil
        return Toggle(title, isOn: Binding(
            get: { controller.calibration.active[part] != nil },
            set: { controller.setReplacement(part, enabled: $0) }
        ))
        .disabled(!active && !available)
    }
}
