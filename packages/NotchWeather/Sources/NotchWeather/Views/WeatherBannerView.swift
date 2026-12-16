//
//  WeatherBannerView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

/// One forecast can announce rain, snow and ice together. Place them side by
/// side so all three times and the forecast disclaimer fit below the notch.
struct WeatherBannerView: View {
    let controller: WeatherController

    var body: some View {
        if !controller.alerts.isEmpty {
            let zone = controller.report?.timeZone ?? .current
            let compact = controller.alerts.count > 1
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    ForEach(controller.alerts.sorted { $0.expectedAt < $1.expectedAt }) { alert in
                        entry(alert, zone: zone, compact: compact)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Text(WeatherAlert.basis)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
        }
    }

    private func entry(_ alert: WeatherAlert, zone: TimeZone, compact: Bool) -> some View {
        let fullTime = WeatherText.alertTime(alert, in: zone)
        return HStack(spacing: compact ? 4 : 10) {
            Image(systemName: alert.code.symbol(isDay: controller.report?.isDay(at: alert.expectedAt) ?? true))
                .symbolRenderingMode(.multicolor)
                .font(compact ? .body : .title2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(compact ? Self.shortTitle(alert) : alert.title)
                    .font(compact ? .callout.bold() : .headline)
                Text(compact ? Self.clock(alert.expectedAt, zone: zone) : fullTime)
                    .font(compact ? .caption : .subheadline)
                    .monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.78)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(alert.title), \(fullTime)")
    }

    static func shortTitle(_ alert: WeatherAlert) -> String {
        alert.code.isHail ? String(localized: "Hail") : alert.category.title
    }

    static func clock(_ date: Date, zone: TimeZone, local: TimeZone = .current) -> String {
        let time = WeatherText.time(date, in: zone)
        guard zone.secondsFromGMT(for: date) != local.secondsFromGMT(for: date) else { return time }
        return "\(time) \(zone.abbreviation(for: date) ?? zone.identifier)"
    }
}
