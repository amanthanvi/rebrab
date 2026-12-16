//
//  WeatherWidget.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// Weather's tray widget (NS-SURF-008): the condition and the temperature, and unless the side
/// asks for the title alone, the place and today's high and low. With a gradient, a day or a
/// night sky behind it (NS-SURF-028). A click opens the system Weather app.
struct WeatherWidget: View {
    let controller: WeatherController
    let style: NotchTrayWidgetStyle
    var open: @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let report = controller.report {
                HStack(spacing: 8) {
                    Image(systemName: report.current.code.symbol(isDay: report.current.isDay))
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 26))
                    Text(WeatherText.temperature(report.current.temperature, unit: controller.settings.unit))
                        .font(.system(size: 26, weight: .medium))
                        .monospacedDigit()
                }
                if !style.showsSimpleTitle, let line = Self.detail(report, place: controller.settings.activePlace?.displayName, unit: controller.settings.unit) {
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Label("No forecast yet", systemImage: "cloud.sun")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            if style.showsGradient, let report = controller.report {
                LinearGradient(colors: Self.sky(isDay: report.current.isDay), startPoint: .top, endPoint: .bottom)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .overlay {
            // A passive preview leaves the first click to the tray itself.
            if style.showsControls {
                NotchTrayWidgetButton(String(localized: "Open Apple Weather")) {
                    open(URL(fileURLWithPath: "/System/Applications/Weather.app"))
                }
            }
        }
    }

    /// The line under the temperature: the place, then today's high and low where known.
    static func detail(_ report: WeatherReport, place: String?, unit: WeatherUnit) -> String? {
        let today = report.daily.first
        let range = today.flatMap { day -> String? in
            guard let high = day.high, let low = day.low else { return nil }
            return String(localized: "H \(WeatherText.temperature(high, unit: unit))  L \(WeatherText.temperature(low, unit: unit))")
        }
        let parts = [place, range].compactMap(\.self).filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func sky(isDay: Bool) -> [Color] {
        isDay ? [Color(red: 0.20, green: 0.45, blue: 0.80).opacity(0.7), Color(red: 0.20, green: 0.45, blue: 0.80).opacity(0.15)]
            : [Color(red: 0.15, green: 0.12, blue: 0.40).opacity(0.75), Color(red: 0.15, green: 0.12, blue: 0.40).opacity(0.15)]
    }
}
