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
                let label = Self.label(banner.content)
                Text(label.title).lineLimit(1).truncationMode(.middle)
                if let levels = label.levels {
                    Text(levels).lineLimit(1).monospacedDigit().layoutPriority(1)
                }
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
        }
    }

    private func symbol(_ content: DeviceBanner.Content) -> String {
        switch content {
        case let .connected(_, kind, _), let .disconnected(_, kind):
            switch kind {
            case .airPods: "airpods"
            case .beats: "headphones"
            case .generic: "dot.radiowaves.left.and.right"
            }
        case .pluggedIn: "powerplug.fill"
        case .charging: "bolt.fill"
        case .charged: "battery.100percent.bolt"
        case .deviceLow, .macLow: "battery.25percent"
        }
    }

    static func label(_ content: DeviceBanner.Content) -> (title: String, levels: String?) {
        switch content {
        case let .connected(name, kind, levels):
            (String(localized: "\(name ?? kind.fallbackName) connected"), levels.flatMap(summary))
        case let .disconnected(name, kind):
            (String(localized: "\(name ?? kind.fallbackName) disconnected"), nil)
        case let .pluggedIn(level):
            (String(localized: "Plugged in, \(level)%"), nil)
        case let .charging(level):
            (String(localized: "Charging, \(level)%"), nil)
        case .charged:
            (String(localized: "Charged"), nil)
        case let .deviceLow(name, components, _):
            (String(localized: "\(name) battery low"), components.map { low in
                low.component.map { String(localized: "\($0) \(low.level)%") } ?? String(localized: "\(low.level)%")
            }.joined(separator: ", "))
        case let .macLow(level):
            (String(localized: "Battery low, \(level)%"), nil)
        }
    }

    static func summary(_ levels: DeviceBatteryLevels) -> String? {
        let parts = [
            levels.left.map { String(localized: "left \($0)%") },
            levels.right.map { String(localized: "right \($0)%") },
            levels.batteryCase.map { String(localized: "case \($0)%") },
            levels.single.map { String(localized: "\($0)%") },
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
            if settings.airPods {
                VStack(alignment: .leading) {
                    Toggle("Show when headphones disconnect", isOn: live($settings.airPodsDisconnects))
                    Toggle("Warn about low headphone batteries", isOn: live($settings.airPodsLow))
                    if settings.airPodsLow { picker("Warn below", selection: live($settings.airPodsThreshold)) }
                    length("AirPods and Beats banner", $settings.airPodsSeconds)
                }
                .padding(.leading, 16)
            }
            Toggle("Other Bluetooth devices", isOn: bluetoothSwitch($settings.devices))
            if settings.devices {
                VStack(alignment: .leading) {
                    Toggle("Show when devices disconnect", isOn: live($settings.deviceDisconnects))
                    Toggle("Show battery levels and warn when low", isOn: live($settings.deviceBattery))
                    if settings.deviceBattery { picker("Warn below", selection: live($settings.deviceThreshold)) }
                    length("Bluetooth device banner", $settings.deviceSeconds)
                }
                .padding(.leading, 16)
            }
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
            if settings.airPods || settings.devices && settings.deviceBattery {
                Text("Battery levels appear only for devices that share them with macOS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Toggle("Mac battery", isOn: live($settings.macBattery))
            if settings.macBattery {
                VStack(alignment: .leading) {
                    Toggle("Plugged in or charging", isOn: live($settings.macCharging))
                    Toggle("Fully charged", isOn: live($settings.macCharged))
                    Toggle("Low Mac battery", isOn: live($settings.macLow))
                    if settings.macLow { picker("Warn below", selection: live($settings.macThreshold)) }
                    if settings.macCharging || settings.macCharged { length("Mac battery banner", $settings.macSeconds) }
                }
                .padding(.leading, 16)
            }
            if settings.macBattery && settings.macLow || settings.warnsWhenLow(accessory: true) || settings.warnsWhenLow(accessory: false) {
                length("Low battery banner", $settings.lowBatterySeconds)
            }
        }
    }

    private func live<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(get: { binding.wrappedValue }, set: { value in
            binding.wrappedValue = value
            changed()
        })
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
