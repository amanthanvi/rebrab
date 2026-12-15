//
//  WeatherViews.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

/// How Weather writes values, in the unit the person chose. Pure, so each is tested.
enum WeatherText {
    /// A measurement as a whole number. A value that isn't finite or is beyond any real measurement shows as 0 instead of
    /// trapping on an out-of-range conversion: the parser already drops those, and this holds for any caller.
    static func whole(_ value: Double) -> Int {
        guard value.isFinite, abs(value) <= OpenMeteoParser.largestMeasurement else { return 0 }
        return Int(value.rounded())
    }

    /// A temperature kept in Celsius, written in the unit chosen.
    static func temperature(_ celsius: Double, unit: WeatherUnit) -> String {
        "\(whole(unit.temperature(fromCelsius: celsius)))°"
    }

    /// The wind, kept in kilometres an hour, written in the unit chosen.
    static func wind(_ report: WeatherReport.Current, unit: WeatherUnit) -> String? {
        guard let speed = report.windSpeed else { return nil }
        let direction = report.windDirection.map { " " + compass($0) } ?? ""
        return "\(whole(unit.windSpeed(fromKilometresPerHour: speed))) \(unit.windSymbol)\(direction)"
    }

    /// The eight-point compass name for a bearing in degrees, from which the wind blows.
    static func compass(_ degrees: Double) -> String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = degrees.truncatingRemainder(dividingBy: 360)
        let index = whole(((normalized < 0 ? normalized + 360 : normalized) / 45).rounded()) % 8
        return names[index]
    }

    static func uv(_ value: Double) -> String {
        let value = Double(whole(value))
        let level = switch value {
        case ..<3: "Low"
        case ..<6: "Moderate"
        case ..<8: "High"
        case ..<11: "Very high"
        default: "Extreme"
        }
        return "\(whole(value)) (\(level))"
    }

    /// A clock time as the place reads it.
    static func time(_ date: Date, in zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone))
    }

    /// A clock time with the zone's name when the place keeps another time than this Mac does at that moment, so "3:00 PM" is
    /// never taken for the Mac's own.
    static func placeTime(_ date: Date, in zone: TimeZone, macZone: TimeZone = .current) -> String {
        let text = time(date, in: zone)
        guard zone.secondsFromGMT(for: date) != macZone.secondsFromGMT(for: date) else { return text }
        return "\(text) \(zone.abbreviation(for: date) ?? zone.identifier) (place time)"
    }

    /// The banner's second line for alert: when it is expected, in the place's own time.
    static func alertTime(_ alert: WeatherAlert, in zone: TimeZone, macZone: TimeZone = .current) -> String {
        "From about \(placeTime(alert.expectedAt, in: zone, macZone: macZone))"
    }

    static func hour(_ date: Date, in zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).hour())
    }

    static func weekday(_ date: Date, in zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).weekday(.abbreviated))
    }

    static func updated(_ fetchedAt: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(fetchedAt) / 60)
        if minutes < 1 { return "Updated just now" }
        if minutes < 60 { return "Updated \(minutes) min ago" }
        return "Updated \(minutes / 60) h ago"
    }

    /// What the page says when the place is "My location" and Location is off.
    static let locationOffMessage = "Location access is off for Rebrab, so \"My location\" isn't used. Allow it again in System Settings › Privacy & Security › Location Services and choose Use my location, or search for a city."

    static func message(for failure: WeatherFailure) -> String {
        switch failure {
        case .networkOff: "Weather has no network access. Turn it on in Privacy › Network access."
        case .unreachable: "Couldn't reach Open-Meteo. It will try again."
        case let .server(status): "Open-Meteo answered with an error (\(status)). It will try again."
        case .tooLarge, .malformed: "Open-Meteo's answer couldn't be read. It will try again."
        }
    }
}

/// The conditions, in the trailing ear: a symbol and the temperature.
struct WeatherCompactView: View {
    let controller: WeatherController

    var body: some View {
        if let report = controller.report {
            // An ear is about 34 pt wide: the symbol and the temperature are small and are never clipped to one of them.
            HStack(spacing: 2) {
                Image(systemName: report.current.code.symbol(isDay: report.current.isDay))
                    .symbolRenderingMode(.multicolor)
                    .imageScale(.small)
                Text(WeatherText.temperature(report.current.temperature, unit: controller.settings.unit))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .font(.system(size: 10))
            .fixedSize()
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(report.current.code.title), \(WeatherText.temperature(report.current.temperature, unit: controller.settings.unit))")
        } else {
            Image(systemName: "cloud.sun").foregroundStyle(.white)
        }
    }
}

/// A forecast-based alert as a banner. It says so, since it is not an official warning.
struct WeatherBannerView: View {
    let controller: WeatherController

    var body: some View {
        if !controller.alerts.isEmpty {
            let zone = controller.report?.timeZone ?? .current
            VStack(alignment: .leading, spacing: 4) {
                ForEach(controller.alerts) { alert in
                    HStack(spacing: 12) {
                        Image(systemName: alert.code.symbol(isDay: controller.report?.isDay(at: alert.expectedAt) ?? true))
                            .symbolRenderingMode(.multicolor)
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(alert.title).font(.headline)
                            Text(WeatherText.alertTime(alert, in: zone)).font(.subheadline)
                        }
                        Spacer(minLength: 0)
                    }
                }
                Text(WeatherAlert.basis).font(.caption).foregroundStyle(.secondary)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The module's tray page: conditions now, the next hours, the next days, sun and moon, and the credit.
struct WeatherTrayView: View {
    let controller: WeatherController

    var body: some View {
        // The tray is about 170 pt high, less than the page can be. The header and the credit stay where they are, and what is
        // between them scrolls, so nothing, the credit included, is ever cut off.
        VStack(alignment: .leading, spacing: 6) {
            header
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    switch controller.status {
                    case .needsPlace:
                        note("Choose a city in Settings › Notch › Weather.")
                    case .networkOff:
                        note(WeatherText.message(for: .networkOff))
                    case .locationOff:
                        note(WeatherText.locationOffMessage)
                    case .loading where controller.report == nil:
                        ProgressView("Loading the forecast…").controlSize(.small)
                    case .loading, .ready, .failed:
                        if let report = controller.report {
                            content(report)
                        } else if case let .failed(failure) = controller.status {
                            note(WeatherText.message(for: failure))
                        }
                    }
                }
            }
            attribution
        }
        .padding(.vertical, 2)
        .foregroundStyle(.white)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack {
            if let place = controller.settings.activePlace {
                Label(place.displayName, systemImage: place.isCurrentLocation ? "location.fill" : "mappin.and.ellipse")
                    .font(.headline)
                    .lineLimit(1)
            } else {
                Text("Weather").font(.headline)
            }
            Spacer()
            if controller.settings.home != nil, controller.settings.away != nil {
                Picker("Place", selection: Binding(get: { controller.settings.activeSlot }, set: { controller.show($0) })) {
                    ForEach(WeatherSlot.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 130)
            }
            Button {
                controller.refreshByRequest()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .help("Refresh")
            .disabled(controller.settings.activePlace == nil)
        }
    }

    @ViewBuilder
    private func content(_ report: WeatherReport) -> some View {
        let settings = controller.settings
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: report.current.code.symbol(isDay: report.current.isDay))
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 34))
            VStack(alignment: .leading, spacing: 2) {
                Text(WeatherText.temperature(report.current.temperature, unit: settings.unit)).font(.system(size: 30, weight: .semibold))
                Text(report.current.code.title).font(.subheadline)
                if case let .failed(failure) = controller.status {
                    Text(WeatherText.message(for: failure)).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
            details(report, settings: settings)
        }
        if !report.hourly.isEmpty {
            hourlyStrip(report)
        }
        if !report.daily.isEmpty {
            dailyList(report, unit: settings.unit)
        }
        HStack(spacing: 14) {
            if settings.showsSun, let today = report.daily.first, let sunrise = today.sunrise, let sunset = today.sunset {
                Label(WeatherText.time(sunrise, in: report.timeZone), systemImage: "sunrise.fill")
                Label(WeatherText.time(sunset, in: report.timeZone), systemImage: "sunset.fill")
            }
            if settings.showsMoon {
                let moon = MoonPhase(at: controller.services.clock())
                Label("\(moon.name.rawValue), \(Int((moon.illumination * 100).rounded()))%", systemImage: moon.name.symbol)
            }
            Spacer(minLength: 0)
            Text(WeatherText.updated(report.fetchedAt, now: controller.services.clock())).foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    private func details(_ report: WeatherReport, settings: WeatherSettings) -> some View {
        let current = report.current
        return VStack(alignment: .leading, spacing: 2) {
            if settings.showsFeelsLike, let feels = current.apparentTemperature {
                Text("Feels like \(WeatherText.temperature(feels, unit: settings.unit))")
            }
            if settings.showsHumidity, let humidity = current.humidity { Text("Humidity \(humidity)%") }
            if settings.showsPrecipitationChance, let chance = report.hour(holding: controller.services.clock())?.precipitationChance {
                Text("Rain chance \(chance)%")
            }
            if settings.showsUV, let uv = current.uvIndex { Text("UV \(WeatherText.uv(uv))") }
            if settings.showsWind, let wind = WeatherText.wind(current, unit: settings.unit) { Text("Wind \(wind)") }
            if settings.showsPressure, let pressure = current.pressure { Text("Pressure \(settings.unit.pressureText(hectopascals: pressure))") }
            if settings.showsCloudCover, let cover = current.cloudCover { Text("Cloud cover \(cover)%") }
        }
        .font(.caption)
    }

    private func hourlyStrip(_ report: WeatherReport) -> some View {
        let now = controller.services.clock()
        let hours = report.hourly.filter { $0.time.addingTimeInterval(3600) > now }.prefix(12)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(Array(hours)) { hour in
                    VStack(spacing: 2) {
                        Text(WeatherText.hour(hour.time, in: report.timeZone)).font(.caption2).foregroundStyle(.secondary)
                        Image(systemName: hour.code.symbol(isDay: report.isDay(at: hour.time.addingTimeInterval(1800)))).symbolRenderingMode(.multicolor)
                        Text(hour.temperature.map { WeatherText.temperature($0, unit: controller.settings.unit) } ?? "-").font(.caption.monospacedDigit())
                    }
                }
            }
        }
    }

    private func dailyList(_ report: WeatherReport, unit: WeatherUnit) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(report.daily.prefix(10)) { day in
                    VStack(spacing: 2) {
                        Text(WeatherText.weekday(day.date, in: report.timeZone)).font(.caption2).foregroundStyle(.secondary)
                        Image(systemName: day.code.symbol(isDay: true)).symbolRenderingMode(.multicolor)
                        Text(day.high.map { WeatherText.temperature($0, unit: unit) } ?? "-").font(.caption.monospacedDigit())
                        Text(day.low.map { WeatherText.temperature($0, unit: unit) } ?? "-").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var attribution: some View {
        HStack(spacing: 6) {
            if let url = URL(string: "https://open-meteo.com/") {
                Link("Weather data by Open-Meteo.com", destination: url)
            }
            if let licence = URL(string: "https://creativecommons.org/licenses/by/4.0/") {
                Link("· CC BY 4.0", destination: licence).foregroundStyle(.secondary)
            }
            Text("· alerts are forecast-based").foregroundStyle(.secondary)
        }
        .font(.caption2)
    }
}
