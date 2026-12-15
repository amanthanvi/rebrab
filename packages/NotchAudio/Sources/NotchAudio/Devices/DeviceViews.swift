//
//  DeviceViews.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// One of the device and battery banners.
struct DeviceBannerView: View {
    let model: DevicesModel
    let key: String

    var body: some View {
        if let banner = model.banners[key] {
            HStack(spacing: 8) {
                Image(systemName: symbol(banner.content))
                Text(text(banner.content)).lineLimit(1)
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
        }
    }

    private func symbol(_ content: DeviceBanner.Content) -> String {
        switch content {
        case let .connected(_, kind, _), let .disconnected(_, kind):
            kind.isAudioAccessory ? "airpods" : "dot.radiowaves.left.and.right"
        case .pluggedIn: "powerplug.fill"
        case .charged: "battery.100percent.bolt"
        case .deviceLow, .macLow: "battery.25percent"
        }
    }

    private func text(_ content: DeviceBanner.Content) -> String {
        switch content {
        case let .connected(name, kind, levels):
            let who = name ?? Self.fallbackName(kind)
            guard let levels, let summary = Self.summary(levels) else { return String(localized: "\(who) connected") }
            return String(localized: "\(who) connected, \(summary)")
        case let .disconnected(name, kind):
            return String(localized: "\(name ?? Self.fallbackName(kind)) disconnected")
        case let .pluggedIn(level):
            return String(localized: "Plugged in, \(level)%")
        case .charged:
            return String(localized: "Charged")
        case let .deviceLow(name, components):
            let parts = components.map { low in low.component.map { "\($0) \(low.level)%" } ?? "\(low.level)%" }.joined(separator: ", ")
            return String(localized: "\(name ?? String(localized: "AirPods")) battery low: \(parts)")
        case let .macLow(level):
            return String(localized: "Battery low, \(level)%")
        }
    }

    static func fallbackName(_ kind: DeviceKind) -> String {
        switch kind {
        case .airPods: String(localized: "AirPods")
        case .beats: String(localized: "Beats")
        case .generic: String(localized: "A Bluetooth device")
        }
    }

    static func summary(_ levels: DeviceBatteryLevels) -> String? {
        let parts = [
            levels.left.map { String(localized: "left \($0)%") },
            levels.right.map { String(localized: "right \($0)%") },
            levels.batteryCase.map { String(localized: "case \($0)%") },
            levels.single.map { "\($0)%" },
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// The AirPods, device and battery settings, under the HUDs'.
struct DeviceSettingsView: View {
    @Bindable var settings: DeviceSettings
    let model: DevicesModel
    /// Asks for Bluetooth: only from these switches and **Allow…**, one request at a time.
    let requestBluetooth: () -> Void
    let changed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("AirPods and Beats", isOn: bluetoothSwitch($settings.airPods))
            Toggle("Other Bluetooth devices", isOn: bluetoothSwitch($settings.devices))
            if settings.needsBluetooth {
                switch model.bluetoothStatus {
                case .granted:
                    EmptyView()
                case .denied:
                    Text("Bluetooth isn't allowed for Rebrab. Allow it in System Settings › Privacy & Security › Bluetooth.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                case .notAsked:
                    // Nothing else asks: the switches' one request, again, hidden while it's waiting.
                    HStack {
                        Text("Waiting for Bluetooth access.").font(.caption).foregroundStyle(.secondary)
                        if !model.requestingBluetooth {
                            Button("Allow…") { requestBluetooth() }.controlSize(.small)
                        }
                    }
                case .unknown:
                    Text("Waiting for Bluetooth access.").font(.caption).foregroundStyle(.secondary)
                }
            }
            picker("Warn when AirPods are at", selection: $settings.airPodsThreshold).disabled(!settings.airPods)
            length("AirPods banner", $settings.airPodsSeconds).disabled(!settings.airPods)
            length("Bluetooth device banner", $settings.deviceSeconds).disabled(!settings.devices)
            Toggle("Mac battery: plugged in, charged and low", isOn: $settings.macBattery)
            picker("Warn when the Mac is at", selection: $settings.macThreshold).disabled(!settings.macBattery)
            length("Mac battery banner", $settings.macSeconds).disabled(!settings.macBattery)
            length("Low battery banner", $settings.lowBatterySeconds)
            Text("AirPods battery levels show only where macOS makes them public; otherwise the banner shows the connection.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        // Edits reach the running readers at once.
        .onChange(of: settings.macBattery) { changed() }
        .onChange(of: settings.airPodsThreshold) { changed() }
        .onChange(of: settings.macThreshold) { changed() }
    }

    private func picker(_ title: LocalizedStringKey, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(DeviceSettings.thresholds, id: \.self) { Text("\($0)%").tag($0) }
        }
        .accessibilityLabel(Text(title))
    }

    private func length(_ title: LocalizedStringKey, _ seconds: Binding<TimeInterval>) -> some View {
        Picker(title, selection: seconds) {
            ForEach(NotchBannerDuration.choices, id: \.self) { Text(NotchBannerDuration.label($0)).tag($0) }
        }
        .accessibilityLabel(Text(title))
    }

    /// A switch that needs Bluetooth asks for it as it's turned on, if macOS hasn't been asked yet.
    private func bluetoothSwitch(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { binding.wrappedValue },
            set: { on in
                binding.wrappedValue = on
                if on, model.bluetoothStatus == .notAsked { requestBluetooth() }
                changed()
            }
        )
    }
}
